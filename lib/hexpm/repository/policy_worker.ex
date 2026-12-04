defmodule Hexpm.Repository.PolicyWorker do
  @moduledoc """
  Publishes an organization's policy to the repository bucket, or removes
  the object once the policy is deleted, and purges it from the CDN.

  A job names the policy by organization and name and reads it when it runs,
  so it publishes whatever the database holds then: the latest edit, or no
  object at all after a delete. Jobs of one policy take the `:policy`
  advisory lock for it, so builds on different nodes don't interleave, and a
  job cancels the queued jobs of the same policy before it reads, since it
  publishes what they would. A job whose insert commits after the cancel is
  left alone and runs on the newer state. The job runs on the `:registry`
  queue with the registry builds, and a failed build retries.
  """

  # Retries as long as the registry builds do, see `Hexpm.Repository.RegistryWorker`.
  use Oban.Worker, queue: :registry, max_attempts: 15

  import Ecto.Query, only: [from: 2]

  alias Hexpm.Accounts.Organization
  alias Hexpm.Repo
  alias Hexpm.Repository.{Policy, PolicyBuilder}

  require Logger

  @insert_batch 1000

  @impl Oban.Worker
  def timeout(_job), do: :timer.minutes(5)

  @doc """
  Enqueues the publish of the policy, or the removal of its object when the
  policy has been deleted by the time the job runs.
  """
  def enqueue(%Policy{} = policy), do: policy |> args() |> new() |> Oban.insert()

  @doc """
  Enqueues the publish of every policy, inserting the jobs in batches.
  Returns how many it enqueued.
  """
  def enqueue_all(), do: enqueue_all(0, 0)

  defp enqueue_all(after_id, count) do
    policies =
      Repo.all(
        from(p in Policy,
          where: p.id > ^after_id,
          order_by: p.id,
          limit: @insert_batch,
          select: struct(p, [:id, :organization_id, :name])
        )
      )

    case policies do
      [] ->
        count

      policies ->
        policies |> Enum.map(&new(args(&1), priority: 2)) |> Oban.insert_all()
        enqueue_all(List.last(policies).id, count + length(policies))
    end
  end

  @doc false
  def args(%Policy{organization_id: organization_id, name: name}) do
    %{"organization_id" => organization_id, "name" => name}
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"organization_id" => organization_id, "name" => name}} = job) do
    Repo.transaction(
      fn ->
        Repo.advisory_xact_lock(:policy,
          sub_key: lock_key(organization_id, name),
          timeout: timeout(job)
        )

        consolidated = cancel(same_args(job))

        case Repo.get(Organization, organization_id) do
          nil ->
            log(job, :skipped, consolidated)
            {:discard, :organization_not_found}

          organization ->
            publish(organization, name)
            log(job, :built, consolidated)
            :ok
        end
      end,
      timeout: timeout(job)
    )
    |> case do
      {:ok, result} -> result
    end
  end

  defp publish(organization, name) do
    policy =
      Repo.one(
        from(p in Policy, where: p.organization_id == ^organization.id and p.name == ^name)
      )

    case policy do
      nil -> PolicyBuilder.delete(organization, name)
      policy -> PolicyBuilder.rebuild(%{policy | organization: organization})
    end
  end

  @doc false
  # The two-key advisory lock takes int4 sub keys.
  def lock_key(organization_id, name), do: :erlang.phash2({organization_id, name}, 2_147_483_648)

  # Queued jobs of the same policy, row-locked so a job on another node that
  # consolidates at the same time skips them.
  defp same_args(%Oban.Job{id: nil}), do: []

  defp same_args(%Oban.Job{id: id, args: args}) do
    worker = Oban.Worker.to_string(__MODULE__)

    Repo.all(
      from(j in Oban.Job,
        where: j.worker == ^worker and j.state == "available" and j.id != ^id,
        where: j.args == ^args,
        order_by: j.id,
        lock: "FOR UPDATE SKIP LOCKED"
      )
    )
  end

  defp cancel([]), do: 0

  defp cancel(siblings) do
    ids = Enum.map(siblings, & &1.id)
    {:ok, cancelled} = Oban.cancel_all_jobs(from(j in Oban.Job, where: j.id in ^ids))
    cancelled
  end

  defp log(%Oban.Job{id: id, args: args}, outcome, consolidated) do
    Logger.info(%{
      message: message(outcome),
      event: event(outcome),
      organization_id: args["organization_id"],
      policy: args["name"],
      job_id: id,
      consolidated: consolidated
    })
  end

  defp message(:built), do: "Policy built"
  defp message(:skipped), do: "Policy build skipped"

  defp event(:built), do: "policy.build"
  defp event(:skipped), do: "policy.build_skipped"
end
