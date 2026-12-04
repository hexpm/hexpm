defmodule Hexpm.Repository.PoliciesTest do
  use Hexpm.DataCase, async: false
  use Oban.Testing, repo: Hexpm.RepoBase

  alias Hexpm.Repository.{Policies, Policy}

  setup do
    user = insert(:user)
    organization = insert(:organization)
    audit_data = audit_data(user)
    %{user: user, organization: organization, audit_data: audit_data}
  end

  defp tab(policy, repository) do
    Enum.find(policy.repositories, &(&1.repository == repository))
  end

  describe "create/3" do
    test "seeds a hexpm tab and the org tab", %{organization: org, audit_data: audit_data} do
      params = %{"name" => "strict-prod", "visibility" => "public"}

      assert {:ok, %{policy: policy}} = Policies.create(org, params, audit: audit_data)
      assert policy.name == "strict-prod"
      assert policy.organization_id == org.id
      assert Enum.map(policy.repositories, & &1.repository) == ["hexpm", org.name]
    end

    test "stores per-repository restrictions", %{organization: org, audit_data: audit_data} do
      params = %{
        "name" => "strict-prod",
        "visibility" => "private",
        "repositories" => [
          %{"repository" => "hexpm", "cooldown" => "14d"},
          %{"repository" => org.name}
        ]
      }

      assert {:ok, %{policy: policy}} = Policies.create(org, params, audit: audit_data)
      assert tab(policy, "hexpm").cooldown == "14d"
      assert tab(policy, org.name).cooldown == nil
    end

    test "returns changeset error for invalid params",
         %{organization: org, audit_data: audit_data} do
      assert {:error, :policy, changeset, _} =
               Policies.create(org, %{"name" => "ab"}, audit: audit_data)

      refute changeset.valid?
    end

    test "writes a policy.create audit log entry",
         %{organization: org, audit_data: audit_data} do
      {:ok, _} =
        Policies.create(org, %{"name" => "strict-prod", "visibility" => "public"},
          audit: audit_data
        )

      assert [%Hexpm.Accounts.AuditLog{action: "policy.create", params: params}] =
               Hexpm.Repo.all(Hexpm.Accounts.AuditLog)

      assert params["name"] == "strict-prod"
      assert hd(Hexpm.Repo.all(Hexpm.Accounts.AuditLog)).organization_id == org.id
    end
  end

  describe "update/3" do
    test "updates visibility and per-repository restrictions",
         %{organization: org, audit_data: audit_data} do
      {:ok, %{policy: policy}} =
        Policies.create(org, %{"name" => "pol1", "visibility" => "public"}, audit: audit_data)

      params = %{
        "visibility" => "private",
        "repositories" => [
          %{"repository" => "hexpm", "cooldown" => "7d"},
          %{"repository" => org.name}
        ]
      }

      assert {:ok, %{policy: updated}} = Policies.update(policy, params, audit: audit_data)

      assert updated.visibility == "private"
      assert tab(updated, "hexpm").cooldown == "7d"
    end

    test "preserves tabs when repositories are not submitted",
         %{organization: org, audit_data: audit_data} do
      {:ok, %{policy: policy}} =
        Policies.create(
          org,
          %{
            "name" => "pol1",
            "visibility" => "public",
            "repositories" => [%{"repository" => "hexpm", "cooldown" => "14d"}]
          },
          audit: audit_data
        )

      {:ok, %{policy: updated}} =
        Policies.update(policy, %{"description" => "updated"}, audit: audit_data)

      assert tab(updated, "hexpm").cooldown == "14d"
    end

    test "sorts submitted numeric override indexes numerically",
         %{organization: org, audit_data: audit_data} do
      overrides =
        Map.new(0..10, fn index ->
          {to_string(index), %{"action" => "allow", "package" => "package_#{index}"}}
        end)

      params = %{
        "name" => "pol1",
        "visibility" => "public",
        "repositories" => %{
          "0" => %{"repository" => "hexpm", "overrides" => overrides}
        }
      }

      assert {:ok, %{policy: policy}} = Policies.create(org, params, audit: audit_data)

      assert Enum.map(tab(policy, "hexpm").overrides, & &1.package) ==
               Enum.map(0..10, &"package_#{&1}")
    end

    test "clears omitted embedded rows from submitted tabs",
         %{organization: org, audit_data: audit_data} do
      {:ok, %{policy: policy}} =
        Policies.create(
          org,
          %{
            "name" => "pol1",
            "visibility" => "public",
            "repositories" => [
              %{
                "repository" => "hexpm",
                "overrides" => [
                  %{"action" => "deny", "package" => "badlib"},
                  %{
                    "action" => "retirement",
                    "package" => "retired_public",
                    "retirement_reason" => 2,
                    "comment" => "known"
                  }
                ]
              },
              %{
                "repository" => org.name,
                "overrides" => [
                  %{"action" => "allow", "package" => "internal"},
                  %{
                    "action" => "retirement",
                    "package" => "retired_internal",
                    "retirement_reason" => 3
                  }
                ]
              }
            ]
          },
          audit: audit_data
        )

      org_tab = tab(policy, org.name)

      params = %{
        "repositories" => [
          %{"id" => tab(policy, "hexpm").id, "repository" => "hexpm", "cooldown" => "7d"},
          %{
            "id" => org_tab.id,
            "repository" => org.name,
            "overrides" => [
              %{"id" => hd(org_tab.overrides).id, "action" => "allow", "package" => "internal"}
            ]
          }
        ]
      }

      assert {:ok, %{policy: updated}} = Policies.update(policy, params, audit: audit_data)

      assert tab(updated, "hexpm").overrides == []
      assert Enum.map(tab(updated, org.name).overrides, & &1.package) == ["internal"]
    end

    test "clears the overrides of every submitted tab in one save",
         %{organization: org, audit_data: audit_data} do
      {:ok, %{policy: policy}} =
        Policies.create(
          org,
          %{
            "name" => "pol1",
            "visibility" => "private",
            "repositories" => [
              %{
                "repository" => "hexpm",
                "overrides" => [
                  %{"action" => "deny", "package" => "badlib"},
                  %{
                    "action" => "retirement",
                    "package" => "retired_public",
                    "retirement_reason" => 2
                  }
                ]
              },
              %{
                "repository" => org.name,
                "overrides" => [
                  %{"action" => "allow", "package" => "internal"},
                  %{
                    "action" => "retirement",
                    "package" => "retired_internal",
                    "retirement_reason" => 3
                  }
                ]
              }
            ]
          },
          audit: audit_data
        )

      params = %{
        "repositories" =>
          Enum.map(policy.repositories, fn tab ->
            %{"id" => tab.id, "repository" => tab.repository, "cooldown" => "3d"}
          end)
      }

      assert {:ok, %{policy: updated}} = Policies.update(policy, params, audit: audit_data)

      assert Enum.map(updated.repositories, & &1.overrides) == [[], []]
      assert Enum.map(updated.repositories, & &1.cooldown) == ["3d", "3d"]

      audit_log =
        Hexpm.Repo.all(Hexpm.Accounts.AuditLog)
        |> Enum.find(&(&1.action == "policy.update"))

      assert Enum.map(audit_log.params["repositories"], & &1["overrides"]) == [[], []]
    end

    test "writes a policy.update audit log entry",
         %{organization: org, audit_data: audit_data} do
      {:ok, %{policy: policy}} =
        Policies.create(org, %{"name" => "pol1", "visibility" => "public"}, audit: audit_data)

      params = %{"repositories" => [%{"repository" => "hexpm", "cooldown" => "7d"}]}
      {:ok, _} = Policies.update(policy, params, audit: audit_data)

      logs =
        Hexpm.Repo.all(Hexpm.Accounts.AuditLog)
        |> Enum.filter(&(&1.action == "policy.update"))

      assert [log] = logs
      assert log.params["name"] == "pol1"
      hexpm = Enum.find(log.params["repositories"], &(&1["repository"] == "hexpm"))
      assert hexpm["cooldown"] == "7d"
      assert log.organization_id == org.id
    end
  end

  describe "delete/2" do
    test "deletes a policy", %{organization: org, audit_data: audit_data} do
      {:ok, %{policy: policy}} =
        Policies.create(org, %{"name" => "doomed", "visibility" => "public"}, audit: audit_data)

      assert {:ok, _} = Policies.delete(policy, audit: audit_data)
      assert is_nil(Policies.get(org, "doomed"))
    end

    test "writes a policy.delete audit log entry",
         %{organization: org, audit_data: audit_data} do
      {:ok, %{policy: policy}} =
        Policies.create(org, %{"name" => "doomed", "visibility" => "public"}, audit: audit_data)

      {:ok, _} = Policies.delete(policy, audit: audit_data)

      logs =
        Hexpm.Repo.all(Hexpm.Accounts.AuditLog)
        |> Enum.filter(&(&1.action == "policy.delete"))

      assert [log] = logs
      assert log.params["name"] == "doomed"
      assert log.organization_id == org.id
    end
  end

  describe "publishing" do
    test "create, update and delete enqueue the policy's job in their transaction",
         %{organization: org, audit_data: audit_data} do
      args = %{"organization_id" => org.id, "name" => "strict-prod"}

      {:ok, %{policy: policy, publish: %Oban.Job{args: ^args, queue: "registry"}}} =
        Policies.create(org, %{"name" => "strict-prod", "visibility" => "public"},
          audit: audit_data
        )

      {:ok, %{policy: policy, publish: %Oban.Job{args: ^args}}} =
        Policies.update(policy, %{"description" => "new"}, audit: audit_data)

      {:ok, %{publish: %Oban.Job{args: ^args}}} = Policies.delete(policy, audit: audit_data)

      assert length(all_enqueued(worker: Hexpm.Repository.PolicyWorker, args: args)) == 3
      refute Hexpm.Store.get(:repo_bucket, "repos/#{org.name}/policies/strict-prod", [])
    end

    test "a change that fails validation enqueues nothing",
         %{organization: org, audit_data: audit_data} do
      {:error, :policy, _changeset, _} =
        Policies.create(org, %{"name" => "ab", "visibility" => "public"}, audit: audit_data)

      refute_enqueued(worker: Hexpm.Repository.PolicyWorker)
    end
  end

  describe "get/2 and all/1" do
    test "returns nil when missing", %{organization: org} do
      assert is_nil(Policies.get(org, "missing"))
    end

    test "returns the policy when present", %{organization: org, audit_data: audit_data} do
      {:ok, %{policy: created}} =
        Policies.create(org, %{"name" => "pol1", "visibility" => "public"}, audit: audit_data)

      assert %Policy{id: id} = Policies.get(org, "pol1")
      assert id == created.id
    end

    test "returns all policies for an org ordered by name",
         %{organization: org, audit_data: audit_data} do
      {:ok, _} =
        Policies.create(org, %{"name" => "zeta", "visibility" => "public"}, audit: audit_data)

      {:ok, _} =
        Policies.create(org, %{"name" => "alpha", "visibility" => "public"}, audit: audit_data)

      names = Policies.all(org) |> Enum.map(& &1.name)
      assert names == ["alpha", "zeta"]
    end
  end
end
