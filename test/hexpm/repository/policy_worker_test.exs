defmodule Hexpm.Repository.PolicyWorkerTest do
  use Hexpm.DataCase, async: false
  use Oban.Testing, repo: Hexpm.RepoBase

  alias Hexpm.Repository.{Policies, PolicyWorker}

  defmodule UnreachableKey do
    @behaviour Hexpm.Repository.SigningKey
    def sign(_key, _bytes), do: raise("KMS POST failed")
    def public_key(_key), do: raise("KMS GET failed")
  end

  setup do
    organization = insert(:organization)
    %{organization: organization, audit_data: audit_data(insert(:user))}
  end

  defp put_env(key, value) do
    original = Application.get_env(:hexpm, key)
    Application.put_env(:hexpm, key, value)
    on_exit(fn -> Application.put_env(:hexpm, key, original) end)
  end

  defp stored(organization, name) do
    if contents = Hexpm.Store.get(:repo_bucket, "repos/#{organization.name}/policies/#{name}", []) do
      public_key = Application.fetch_env!(:hexpm, :public_key)
      {:ok, policy} = :hex_registry.unpack_policy(contents, organization.name, name, public_key)
      policy
    end
  end

  defp create(organization, audit_data, params) do
    {:ok, %{policy: policy}} = Policies.create(organization, params, audit: audit_data)
    policy
  end

  defp jobs(policy) do
    Repo.all(
      from(j in Oban.Job,
        where: j.worker == "Hexpm.Repository.PolicyWorker",
        where: j.args == ^PolicyWorker.args(policy),
        order_by: j.id
      )
    )
  end

  test "publishes the policy and enqueues a verified purge", %{
    organization: org,
    audit_data: audit_data
  } do
    create(org, audit_data, %{"name" => "strict", "visibility" => "public"})

    assert_enqueued(
      worker: PolicyWorker,
      queue: :registry,
      args: %{"organization_id" => org.id, "name" => "strict"}
    )

    refute stored(org, "strict")
    assert %{success: 1} = Oban.drain_queue(queue: :registry)
    assert %{name: "strict", visibility: :VISIBILITY_PUBLIC} = stored(org, "strict")

    keys = ["policy/#{org.name}/strict"]
    assert %{"keys" => ^keys, "verify" => [%{"etag" => etag}]} = purge_args(keys)
    assert is_binary(etag)
  end

  test "two quick edits end with the latest one published, whichever job runs first", %{
    organization: org,
    audit_data: audit_data
  } do
    policy = create(org, audit_data, %{"name" => "strict", "visibility" => "public"})

    {:ok, %{policy: policy}} =
      Policies.update(policy, %{"description" => "one"}, audit: audit_data)

    {:ok, _} = Policies.update(policy, %{"description" => "two"}, audit: audit_data)

    [first, second, third] = jobs(policy)

    assert :ok = PolicyWorker.perform(second)
    assert %{description: "two"} = stored(org, "strict")

    states = Map.new(jobs(policy), &{&1.id, &1.state})
    assert states[first.id] == "cancelled"
    assert states[third.id] == "cancelled"
  end

  test "a delete after an update ends with the object gone", %{
    organization: org,
    audit_data: audit_data
  } do
    policy = create(org, audit_data, %{"name" => "strict", "visibility" => "private"})
    assert %{success: 1} = Oban.drain_queue(queue: :registry)
    assert stored(org, "strict")

    {:ok, %{policy: policy}} =
      Policies.update(policy, %{"description" => "new"}, audit: audit_data)

    {:ok, _} = Policies.delete(policy, audit: audit_data)

    assert %{failure: 0} = Oban.drain_queue(queue: :registry)
    refute stored(org, "strict")

    assert purge_args(["policy/#{org.name}/strict"])["verify"] == [
             %{
               "url" => "http://localhost:5000/repos/#{org.name}/policies/strict",
               "etag" => nil,
               "repository" => org.name
             }
           ]
  end

  test "a policy recreated under a deleted name stays published", %{
    organization: org,
    audit_data: audit_data
  } do
    policy = create(org, audit_data, %{"name" => "strict", "visibility" => "public"})
    {:ok, _} = Policies.delete(policy, audit: audit_data)
    create(org, audit_data, %{"name" => "strict", "visibility" => "private"})

    [_create, delete, _recreate] = jobs(policy)
    assert :ok = PolicyWorker.perform(delete)
    assert %{visibility: :VISIBILITY_PRIVATE} = stored(org, "strict")
  end

  test "a change that can't be signed is saved and published once signing works", %{
    organization: org,
    audit_data: audit_data
  } do
    policy = create(org, audit_data, %{"name" => "strict", "visibility" => "public"})
    assert %{success: 1} = Oban.drain_queue(queue: :registry)

    signing_keys = Application.get_env(:hexpm, :registry_signing_keys)
    put_env(:registry_signing_keys, [{UnreachableKey, "key"}])
    assert {:ok, _} = Policies.update(policy, %{"description" => "new"}, audit: audit_data)
    assert Policies.get(org, "strict").description == "new"

    assert %{failure: 1} = Oban.drain_queue(queue: :registry)
    assert [_completed, %Oban.Job{state: "retryable"} = job] = jobs(policy)
    assert Map.get(stored(org, "strict"), :description) == nil

    Application.put_env(:hexpm, :registry_signing_keys, signing_keys)
    assert :ok = PolicyWorker.perform(job)
    assert %{description: "new"} = stored(org, "strict")
  end

  test "discards the job when the organization is gone", %{
    organization: org,
    audit_data: audit_data
  } do
    policy = create(org, audit_data, %{"name" => "strict", "visibility" => "public"})
    [job] = jobs(policy)

    assert {:discard, :organization_not_found} =
             perform_job(PolicyWorker, %{job.args | "organization_id" => -1})
  end

  test "waits while another build holds the policy's lock", %{
    organization: org,
    audit_data: audit_data
  } do
    put_env(:skip_advisory_locks, false)
    policy = create(org, audit_data, %{"name" => "strict", "visibility" => "public"})
    parent = self()

    holder =
      spawn_link(fn ->
        :ok = Ecto.Adapters.SQL.Sandbox.checkout(Hexpm.RepoBase)

        Hexpm.RepoBase.query!("SELECT pg_advisory_xact_lock($1, $2)", [
          Hexpm.RepoBase.advisory_lock_key(:policy),
          PolicyWorker.lock_key(org.id, "strict")
        ])

        send(parent, :locked)

        receive do
          :release -> :ok
        end
      end)

    assert_receive :locked
    task = Task.async(fn -> perform_job(PolicyWorker, PolicyWorker.args(policy)) end)

    refute Task.yield(task, 300)
    refute stored(org, "strict")

    send(holder, :release)
    assert Task.await(task) == :ok
    assert stored(org, "strict")
  end

  test "retries through hours of failures before it discards the job" do
    %Ecto.Changeset{changes: %{max_attempts: max_attempts}} = PolicyWorker.new(%{})

    backoff =
      Enum.sum_by(1..(max_attempts - 1), fn attempt ->
        PolicyWorker.backoff(%Oban.Job{attempt: attempt, max_attempts: max_attempts})
      end)

    assert backoff >= :timer.hours(9) |> div(1000)
  end
end
