defmodule Hexpm.Repository.PolicyBuilder do
  @moduledoc """
  Encodes, signs, uploads, and Fastly-purges a `Policy` resource.
  `Hexpm.Repository.PolicyWorker` runs the upload; the purge is a
  `Hexpm.CDN.PurgeWorker` job enqueued in the worker's transaction.
  """

  alias Hexpm.Accounts.Organization
  alias Hexpm.Repository.{Policy, Storage}

  @doc """
  Builds the signed, gzipped Policy payload (no upload).

  The policy must be preloaded with `:organization`.
  """
  @spec build(Policy.t()) :: binary()
  def build(%Policy{} = policy) do
    policy
    |> to_protobuf_map()
    |> :hex_registry.encode_policy()
    |> Storage.sign_and_gzip(:policy)
  end

  @doc """
  Builds and uploads the policy to the repo bucket, then enqueues the
  purge of its Fastly surrogate key. Preloads `:organization` if needed.

  Call it from `Hexpm.Repository.PolicyWorker`, which holds the policy's
  lock and the transaction the purge is enqueued in.
  """
  @spec rebuild(Policy.t()) :: :ok
  def rebuild(%Policy{} = policy) do
    policy = Hexpm.Repo.preload(policy, :organization)
    contents = build(policy)
    cdn_key = cdn_key(policy.organization, policy.name)
    write = Hexpm.CDN.next_write()
    store_key = store_key(policy.organization, policy.name)
    etag = Storage.put_object(store_key, contents, [cdn_key], cache_control(policy), write)
    target = verify_target(policy.visibility, policy.organization, store_key, etag, write)
    Hexpm.CDN.purge(:fastly_hexrepo, cdn_key, verify: [target])
    :ok
  end

  @doc """
  Deletes the organization's policy object and enqueues the purge of its CDN
  key. Takes the name rather than the policy, which is gone by the time this
  runs. Call it from `Hexpm.Repository.PolicyWorker`, like `rebuild/1`.
  """
  @spec delete(Organization.t(), String.t()) :: :ok
  def delete(%Organization{} = organization, name) do
    store_key = store_key(organization, name)
    Storage.delete_object(store_key)
    target = verify_target(:deleted, organization, store_key, nil, Hexpm.CDN.next_write())
    Hexpm.CDN.purge(:fastly_hexrepo, cdn_key(organization, name), verify: [target])
    :ok
  end

  # The CDN serves a public policy to anyone, and everything else, a missing
  # object included, only with a token for the organization's repository. A
  # deleted policy's visibility went with it, so its check sends the token.
  defp verify_target("public", _organization, store_key, etag, write) do
    %{url: Hexpm.Utils.cdn_url(store_key), etag: etag, write: write}
  end

  defp verify_target(_visibility, organization, store_key, etag, write) do
    %{
      url: Hexpm.Utils.cdn_url(store_key),
      etag: etag,
      write: write,
      repository: organization.name
    }
  end

  defp to_protobuf_map(policy) do
    repositories =
      policy.repositories
      |> Enum.filter(&publish_repository?(&1, policy.visibility))
      |> Enum.map(&repository_to_protobuf/1)

    %{
      repository: policy.organization.name,
      name: policy.name,
      visibility: visibility_to_enum(policy.visibility),
      repositories: repositories
    }
    |> maybe_put(:description, policy.description)
  end

  # A public policy is fetchable by anyone, so it only publishes rules for the
  # public `hexpm` repository; a private policy publishes every tab.
  defp publish_repository?(_repository_policy, "private"), do: true

  defp publish_repository?(repository_policy, "public"),
    do: repository_policy.repository == "hexpm"

  defp repository_to_protobuf(repository_policy) do
    %{
      repository: repository_policy.repository,
      overrides: Enum.map(repository_policy.overrides, &override_to_protobuf/1)
    }
    |> maybe_put_restriction(repository_policy)
  end

  defp maybe_put_restriction(map, repository_policy) do
    restriction =
      %{}
      |> maybe_put(:advisory_min_severity, repository_policy.advisory_min_severity)
      |> maybe_put_reasons(repository_policy.retirement_reasons)
      |> maybe_put(:cooldown, repository_policy.cooldown)

    if restriction == %{}, do: map, else: Map.put(map, :restriction, restriction)
  end

  defp override_to_protobuf(override) do
    %{
      action: action_to_enum(override.action),
      ref: maybe_put(%{package: override.package}, :requirement, override.requirement)
    }
    |> maybe_put(:advisory_id, override.advisory_id)
    |> maybe_put(:retirement_reason, override.retirement_reason)
    |> maybe_put(:comment, override.comment)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp maybe_put_reasons(map, nil), do: map
  defp maybe_put_reasons(map, []), do: map
  defp maybe_put_reasons(map, reasons), do: Map.put(map, :retirement_reasons, reasons)

  defp visibility_to_enum("public"), do: :VISIBILITY_PUBLIC
  defp visibility_to_enum("private"), do: :VISIBILITY_PRIVATE

  defp action_to_enum(:allow), do: :OVERRIDE_ACTION_ALLOW
  defp action_to_enum(:deny), do: :OVERRIDE_ACTION_DENY
  defp action_to_enum(:advisory), do: :OVERRIDE_ACTION_ADVISORY
  defp action_to_enum(:retirement), do: :OVERRIDE_ACTION_RETIREMENT
  defp action_to_enum(:cooldown), do: :OVERRIDE_ACTION_COOLDOWN

  defp store_key(organization, name), do: "repos/#{organization.name}/policies/#{name}"

  defp cdn_key(organization, name), do: "policy/#{organization.name}/#{name}"

  defp cache_control(%{visibility: "public"}), do: "public, max-age=600"
  defp cache_control(%{visibility: "private"}), do: "private, max-age=60"
end
