defmodule Hexpm.Repository.Releases do
  use Hexpm.Context

  alias Hexpm.Accounts.OptionalEmails
  alias Hexpm.Repository.ReleaseDocLinks

  @publish_timeout 60_000

  def all(package) do
    Release.all(package)
    |> Repo.all()
    |> Release.sort()
  end

  @doc """
  Sets `vulnerable?` on the given releases.

  Only the pages that display the flag call this, and only for the releases they
  display. Asking per release inside the query that loads them costs an index
  probe each, which is most of that query's work and answers no for all but one
  release in a hundred.
  """
  def mark_vulnerable([]), do: []

  def mark_vulnerable(releases) do
    vulnerable =
      releases
      |> Enum.map(& &1.id)
      |> Release.vulnerable_ids()
      |> Repo.all()
      |> MapSet.new()

    Enum.map(releases, &%{&1 | vulnerable?: MapSet.member?(vulnerable, &1.id)})
  end

  def mark_vulnerable_one(nil), do: nil
  def mark_vulnerable_one(release), do: hd(mark_vulnerable([release]))

  def count() do
    Repo.one!(Release.count())
  end

  def recent(repository, count) do
    Repo.all(Release.recent(repository, count))
  end

  def get(package, version) do
    release = Repo.get_by(assoc(package, :releases), version: version)
    release && %{release | package: package}
  end

  def get(repository, package, version) when is_binary(package) do
    package = Packages.get(repository, package)
    package && get(package, version)
  end

  def exists?(repository, package, version) when is_binary(repository) and is_binary(package) do
    release_query(repository, package, version)
    |> Repo.exists?()
  end

  def docs_exist?(repository, package, version)
      when is_binary(repository) and is_binary(package) do
    from(r in release_query(repository, package, version), where: r.has_docs)
    |> Repo.exists?()
  end

  @doc """
  Stores the documentation files found in a release's file list, replacing
  any stored before. Nothing is stored for a release that no longer exists.
  """
  def put_doc_files(repository, package, version, file_paths) do
    files = Hexpm.Docs.Files.resolve_all(file_paths)
    now = DateTime.utc_now()

    query =
      from(r in release_query(repository, package, version),
        select: %{
          release_id: r.id,
          files: type(^files, :map),
          inserted_at: ^now,
          updated_at: ^now
        }
      )

    Repo.insert_all(ReleaseDocFiles, query,
      on_conflict: {:replace, [:files, :updated_at]},
      conflict_target: :release_id
    )

    :ok
  end

  @doc "The documentation files stored for `release`, as kind => filename."
  def doc_files(%Release{id: id}) do
    from(d in ReleaseDocFiles, where: d.release_id == ^id, select: d.files)
    |> Repo.one()
    |> case do
      nil -> %{}
      files -> parse_doc_files(files)
    end
  end

  @doc """
  Up to `limit` releases after `after_id` with no stored documentation files,
  as `{id, repository, package, version}`.
  """
  def missing_doc_files(after_id, limit) do
    from(r in Release,
      join: p in assoc(r, :package),
      join: repository in assoc(p, :repository),
      left_join: d in ReleaseDocFiles,
      on: d.release_id == r.id,
      where: r.id > ^after_id and is_nil(d.release_id),
      order_by: r.id,
      limit: ^limit,
      select: {r.id, repository.name, p.name, r.version}
    )
    |> Repo.all()
    |> Enum.map(fn {id, repository, package, version} ->
      {id, repository, package, to_string(version)}
    end)
  end

  @doc """
  Stores documentation files from `{release_id, file_paths}` pairs, skipping
  releases that already have them.
  """
  def insert_missing_doc_files(entries) do
    now = DateTime.utc_now()

    rows =
      Enum.map(entries, fn {release_id, file_paths} ->
        %{
          release_id: release_id,
          files: Hexpm.Docs.Files.resolve_all(file_paths),
          inserted_at: now,
          updated_at: now
        }
      end)

    Repo.insert_all(ReleaseDocFiles, rows, on_conflict: :nothing, conflict_target: :release_id)
    :ok
  end

  # Kinds no longer in `Hexpm.Docs.Files` are dropped.
  defp parse_doc_files(files) do
    for {kind, filename} <- files,
        kind = Hexpm.Docs.Files.parse_segment(kind),
        into: %{},
        do: {kind, filename}
  end

  def doc_links(release_id) do
    Repo.one(from d in ReleaseDocLinks, where: d.release_id == ^release_id, select: d.links)
  end

  # During a rolling upgrade, only the operator-initiated backfill can
  # create rows. Every worker must maintain them before that scan starts.
  def update_doc_links(repository, package, version, checksum, links) do
    ids =
      from(r in release_query(repository, package, version), where: r.has_docs, select: r.id)

    Repo.update_all(from(d in ReleaseDocLinks, where: d.release_id in subquery(ids)),
      set: [checksum: checksum, links: links, updated_at: DateTime.utc_now()]
    )
  end

  def insert_doc_links(id, checksum, links) do
    now = DateTime.utc_now()

    query =
      from(r in Release,
        where: r.id == ^id and r.has_docs,
        select: %{
          release_id: r.id,
          checksum: type(^checksum, :binary),
          links: type(^links, :map),
          inserted_at: ^now,
          updated_at: ^now
        }
      )

    Repo.insert_all(ReleaseDocLinks, query, on_conflict: :nothing, conflict_target: :release_id)
  end

  def delete_doc_links(repository, package, version) do
    ids =
      from(r in release_query(repository, package, version), where: not r.has_docs, select: r.id)

    Repo.delete_all(from d in ReleaseDocLinks, where: d.release_id in subquery(ids))
  end

  def missing_doc_archive(id) do
    from(r in Release,
      join: p in assoc(r, :package),
      join: repository in assoc(p, :repository),
      left_join: d in ReleaseDocLinks,
      on: d.release_id == r.id,
      where: r.id == ^id and r.has_docs and is_nil(d.release_id),
      select: {repository.name, p.name, r.version}
    )
    |> Repo.one()
  end

  def missing_doc_links(after_id, limit) do
    latest =
      from(r in Release, where: r.package_id == parent_as(:release).package_id, select: r.id)
      |> Release.latest_query(only_stable: true, unstable_fallback: true)

    from(r in Release,
      as: :release,
      join: f in ReleaseDocFiles,
      on: f.release_id == r.id,
      left_join: d in ReleaseDocLinks,
      on: d.release_id == r.id,
      where: r.id > ^after_id and r.has_docs and is_nil(d.release_id),
      where:
        fragment(
          "EXISTS (SELECT FROM jsonb_each_text(?) WHERE value ~* '[.](md|markdown)$')",
          f.files
        ),
      where: r.id == subquery(latest),
      order_by: r.id,
      limit: ^limit,
      select: r.id
    )
    |> Repo.all()
  end

  defp release_query(repository, package, version) do
    from(r in Release,
      join: p in assoc(r, :package),
      join: repository in assoc(p, :repository),
      where: repository.name == ^repository and p.name == ^package and r.version == ^version
    )
  end

  def latest_version(repository, package, opts)
      when is_binary(repository) and is_binary(package) do
    latest_release =
      from(r in Release,
        where: r.package_id == parent_as(:package).id,
        select: struct(r, [:version, :has_docs])
      )
      |> Release.latest_query(opts)

    from(p in Package,
      as: :package,
      join: repository in Repository,
      on: repository.id == p.repository_id,
      where: repository.name == ^repository and p.name == ^package,
      inner_lateral_join: release in subquery(latest_release),
      on: true,
      select: release.version
    )
    |> Repo.one()
  end

  def package_versions(packages) do
    Release.package_versions(packages)
    |> Repo.all()
    |> Enum.into(%{})
  end

  def docs_versions(repository, package) do
    from(r in Release,
      join: p in Package,
      on: p.id == r.package_id,
      join: repository in Repository,
      on: repository.id == p.repository_id,
      where: repository.name == ^repository and p.name == ^package and r.has_docs,
      select: {r.version, r.retirement}
    )
    |> Repo.all()
    |> Enum.map(fn {version, retirement} -> {parse_version(version), retirement} end)
    |> then(fn releases ->
      versions = releases |> Enum.map(&elem(&1, 0)) |> Enum.sort({:desc, Version})
      retired = for {version, retirement} <- releases, retirement, into: MapSet.new(), do: version
      {versions, retired}
    end)
  end

  def preload(release, keys) do
    preload = Enum.map(keys, &preload_field(release, &1))
    Repo.preload(release, preload)
  end

  def publish(repository, package, user, body, meta, inner_checksum, outer_checksum, opts) do
    if Hexpm.Repository.StagedReleases.required?(repository, package, opts[:audit]) do
      Hexpm.Repository.StagedReleases.stage(
        repository,
        body,
        meta,
        inner_checksum,
        outer_checksum,
        opts
      )
      |> staged_result()
    else
      result =
        publish_transaction(repository, package, user, meta, inner_checksum, outer_checksum, opts)

      case result do
        {:error, :publish_policy, :staging_required, _} ->
          Hexpm.Repository.StagedReleases.stage(
            repository,
            body,
            meta,
            inner_checksum,
            outer_checksum,
            opts
          )
          |> staged_result()

        result ->
          complete_publish(result, user, body)
      end
    end
  end

  defp staged_result({:error, error}), do: {:error, :staged, error}
  defp staged_result(result), do: result

  @doc false
  def publish_transaction(repository, package, user, meta, inner_checksum, outer_checksum, opts) do
    Repo.write_mode!()

    audit_data = Keyword.fetch!(opts, :audit)
    replace? = Keyword.fetch!(opts, :replace)
    workload_identity = Keyword.get(opts, :workload_identity)

    Multi.new()
    |> Multi.run(:repository, fn _, _ -> {:ok, repository} end)
    |> Multi.run(:staged_reservation, fn _, _ ->
      Hexpm.Repository.StagedReleases.check_reservation(
        repository,
        meta,
        opts[:staged_release_id]
      )
    end)
    |> Multi.run(:publish_policy, fn _, _ ->
      Hexpm.Repository.StagedReleases.check_direct_policy(
        repository,
        package,
        audit_data,
        opts[:approved_by_id]
      )
    end)
    |> Multi.run(:superseded_staged_release, fn _, %{staged_reservation: staged} ->
      Hexpm.Repository.StagedReleases.remove_superseded(staged)
    end)
    |> Multi.run(:reserved_packages, fn _, _ -> {:ok, reserved_packages(repository, meta)} end)
    |> create_package(repository, package, user, meta, opts[:owner])
    |> create_release(
      package,
      user,
      inner_checksum,
      outer_checksum,
      meta,
      replace?,
      workload_identity
    )
    |> Multi.run(:matched_advisories, fn repo, %{release: release} ->
      Hexpm.Security.Advisories.affect_release_with_existing_advisories(repo, release)
    end)
    |> Multi.run(:package_dependants, fn repo, %{package: package} ->
      PackageDependants.recompute_for_package(repo, package)
    end)
    |> Multi.run(:approved_by, fn repo, %{release: release} ->
      if release.approved_by_id == opts[:approved_by_id],
        do: {:ok, release},
        else: repo.update(Ecto.Changeset.change(release, approved_by_id: opts[:approved_by_id]))
    end)
    |> audit_publish(audit_data)
    |> Repo.transaction(timeout: @publish_timeout)
  end

  def publish_docs(package, release, body_path, opts) do
    if opts[:approved_by_id] do
      publish_docs_now(package, release, body_path, opts[:audit])
    else
      result =
        Repo.transaction(fn -> publish_direct_docs(package, release, body_path, opts[:audit]) end,
          timeout: @publish_timeout
        )

      case result do
        {:ok, result} ->
          result

        {:error, :staging_required} ->
          Hexpm.Repository.StagedReleases.stage_docs(
            package.repository,
            package.name,
            release.version,
            body_path,
            opts[:audit]
          )
      end
    end
  end

  defp publish_direct_docs(package, release, body_path, audit) do
    Hexpm.Repository.StagedReleases.lock_name(package.repository, package.name)

    policy =
      Hexpm.Repository.StagedReleases.check_direct_policy(package.repository, package, audit, nil)

    case policy do
      {:ok, _} -> publish_docs_now(package, release, body_path, audit)
      {:error, :staging_required} -> Repo.rollback(:staging_required)
    end
  end

  defp publish_docs_now(package, release, body_path, audit_data) do
    Repo.write_mode!()
    Assets.push_docs(release, body_path)

    now = DateTime.utc_now()
    release_changeset = Ecto.Changeset.change(release, has_docs: true)
    package_changeset = Ecto.Changeset.change(release.package, docs_updated_at: now)

    {:ok, _} =
      result =
      Multi.new()
      |> Multi.update(:release, release_changeset)
      |> Multi.update(:package, package_changeset)
      |> audit(audit_data, "docs.publish", {package, release})
      |> Repo.transaction()

    :telemetry.execute([:hexpm, :repository, :publish_docs], %{count: 1}, %{})
    result
  end

  def revert(package, release, audit: audit_data) do
    Multi.new()
    |> Multi.run(:publish_policy, fn _, _ -> revert_policy(package, release, audit_data) end)
    |> Multi.delete(:release, Release.delete(release))
    |> audit_revert(audit_data, package, release)
    |> Multi.run(:release_count, &release_count/2)
    |> Multi.run(:package, &maybe_delete_package/2)
    |> Multi.run(:package_dependants, &recompute_package_dependants/2)
    |> Multi.run(:registry, &revert_registry/2)
    |> Multi.run(:registry_index, fn _repo, %{release: release} ->
      RegistryWorker.enqueue_repository(release.package.repository)
    end)
    |> Repo.transaction(timeout: @publish_timeout)
    |> revert_result()
  end

  defp revert_registry(_repo, %{release_count: 0, package: package}) do
    RegistryWorker.enqueue_package_delete(package)
  end

  defp revert_registry(_repo, %{package: package}) do
    RegistryWorker.enqueue_package(package)
  end

  defp recompute_package_dependants(_repo, %{release_count: 0}), do: {:ok, :skipped}

  defp recompute_package_dependants(repo, %{package: package}) do
    PackageDependants.recompute_for_package(repo, package)
  end

  def revert_docs(release, audit: audit_data) do
    now = DateTime.utc_now()
    release_changeset = Ecto.Changeset.change(release, has_docs: false)
    package_changeset = Ecto.Changeset.change(release.package, docs_updated_at: now)

    result =
      Multi.new()
      |> Multi.run(:publish_policy, fn _, _ ->
        revert_policy(release.package, release, audit_data)
      end)
      |> Multi.update(:release, release_changeset)
      |> Multi.update(:package, package_changeset)
      |> audit(audit_data, "docs.revert", {release.package, release})
      |> Repo.transaction()

    case result do
      {:ok, _} -> Assets.revert_docs(release)
      error -> error
    end
  end

  defp revert_policy(package, release, audit_data) do
    Hexpm.Repository.StagedReleases.lock_name(package.repository, package.name)

    policy =
      Hexpm.Repository.StagedReleases.check_direct_policy(
        package.repository,
        package,
        audit_data,
        nil
      )

    with {:ok, _} <- policy, do: Hexpm.Repository.StagedReleases.check_revert(release)
  end

  def retire(package, release, params, audit: audit_data) do
    params = %{"retirement" => params}

    Multi.new()
    |> Multi.run(:repository, fn _, _ -> {:ok, package.repository} end)
    |> Multi.update(:package, Ecto.Changeset.change(package, []), force: true)
    |> Multi.update(:release, Release.retire(release, params))
    |> audit_retire(audit_data, package)
    |> Multi.run(:registry, fn _repo, %{package: package} ->
      RegistryWorker.enqueue_package(package)
    end)
    |> Repo.transaction()
    |> retire_result()
  end

  def retire(package, params, opts) do
    audit_data = Keyword.fetch!(opts, :audit)
    replace? = Keyword.get(opts, :replace, false)
    params = %{"retirement" => params}

    Multi.new()
    |> Multi.run(:repository, fn _, _ -> {:ok, package.repository} end)
    |> Multi.update(:package, Ecto.Changeset.change(package, []), force: true)
    |> Multi.run(:retirement, fn _, _ -> validate_retirement(params) end)
    |> Multi.run(:releases, fn repo, _ ->
      query = from(r in assoc(package, :releases), lock: "FOR UPDATE")
      query = if replace?, do: query, else: from(r in query, where: is_nil(r.retirement))

      {:ok, repo.all(query)}
    end)
    |> Multi.merge(fn %{releases: releases} ->
      Enum.reduce(releases, Multi.new(), fn release, multi ->
        key = {:release, release.id}

        Multi.update(multi, key, Release.retire(release, params))
      end)
      |> Multi.merge(fn changes ->
        retirements =
          Enum.map(releases, fn release ->
            {package, Map.fetch!(changes, {:release, release.id})}
          end)

        if retirements == [] do
          Multi.new()
        else
          audit_many(Multi.new(), audit_data, "release.retire", retirements)
        end
      end)
    end)
    |> Multi.run(:registry, fn _repo, %{package: package} ->
      RegistryWorker.enqueue_package(package)
    end)
    |> Repo.transaction(timeout: @publish_timeout)
    |> retire_all_result()
  end

  def unretire(package, release, audit: audit_data) do
    Multi.new()
    |> Multi.run(:repository, fn _, _ -> {:ok, package.repository} end)
    |> Multi.update(:package, Ecto.Changeset.change(package, []), force: true)
    |> Multi.update(:release, Release.unretire(release))
    |> audit_unretire(audit_data, package)
    |> Multi.run(:registry, fn _repo, %{package: package} ->
      RegistryWorker.enqueue_package(package)
    end)
    |> Repo.transaction()
    |> retire_result()
  end

  # The registry build is enqueued after the tarball is in the store, so the
  # registry never names a release whose tarball is not there yet.
  @doc false
  def complete_publish({:ok, %{package: package, approved_by: release} = result}, user, body) do
    release = %{release | package: package}

    Assets.push_release(release, body)
    {:ok, _} = RegistryWorker.enqueue_package(package)
    {:ok, _} = RegistryWorker.enqueue_repository(result.repository)
    email_package_owners(package, release, user)
    :telemetry.execute([:hexpm, :repository, :publish], %{count: 1}, %{})

    {:ok, %{result | release: release, package: package}}
  end

  def complete_publish(result, _user, _body), do: result

  defp retire_result({:ok, _changes}), do: :ok

  defp retire_result(result), do: result

  defp retire_all_result({:ok, %{releases: releases}}), do: {:ok, length(releases)}

  defp retire_all_result(result), do: result

  defp validate_retirement(params) do
    changeset = Release.retire(%Release{}, params)

    if changeset.valid? do
      {:ok, params}
    else
      {:error, changeset}
    end
  end

  defp revert_result({:ok, %{release: release}}) do
    Assets.revert_release(release)
    package = release.package
    {:ok, _} = Hexpm.Diff.CacheDeleteWorker.enqueue(package.repository.name, package.name)
    :ok
  end

  defp revert_result(result), do: result

  defp package_changeset(repository, nil, user, meta, owner) do
    repository
    |> Package.build(user, %{"name" => meta["name"], "meta" => meta}, owner)
    |> validate_owner(repository, user, owner)
  end

  defp package_changeset(_repository, package, _user, meta, owner) do
    changeset = Package.update(package, %{"meta" => meta})

    if owner,
      do: add_error(changeset, :owner, "can only be set when the package is created"),
      else: changeset
  end

  # The publisher creates the package on the organization's behalf, so it has to
  # be a person who can publish the organization's packages.
  defp validate_owner(changeset, _repository, _user, nil), do: changeset

  defp validate_owner(changeset, repository, user, owner) do
    cond do
      repository.id != 1 ->
        add_error(changeset, :owner, "can only be set for packages in the hexpm repository")

      not match?(%User{}, user) or User.organization?(user) ->
        add_error(changeset, :owner, "can only be set when a user publishes the package")

      not Organizations.access?(owner, user, "write") ->
        add_error(changeset, :owner, "must be an organization where you have write access")

      true ->
        changeset
    end
  end

  @doc false
  def validate_staged(repository, package, user, meta, inner_checksum, outer_checksum, opts) do
    reserved = reserved_packages(repository, meta)

    package_changeset = package_changeset(repository, package, user, meta, opts[:owner])

    with {:ok, package} <-
           apply_action(validate_reserved_package(package_changeset, reserved), :insert) do
      params = %{
        "version" => meta["version"],
        "app" => meta["app"],
        "requirements" => normalize_requirements(meta["requirements"]),
        "meta" => meta
      }

      release =
        with true <- not is_nil(package.id),
             {:ok, version} <- Version.parse(meta["version"]) do
          Repo.get_by(assoc(package, :releases), version: version)
        else
          _ -> nil
        end

      changeset =
        if release do
          %{release | package: package}
          |> preload([:requirements, :publisher])
          |> Release.update(
            user,
            params,
            inner_checksum,
            outer_checksum,
            opts[:replace],
            opts[:workload_identity]
          )
        else
          Release.build(
            package,
            user,
            params,
            inner_checksum,
            outer_checksum,
            opts[:replace],
            opts[:workload_identity]
          )
        end

      changeset
      |> validate_reserved_version(reserved)
      |> apply_action(if(release, do: :update, else: :insert))
    end
  end

  defp create_package(multi, repository, package, user, meta, owner) do
    changeset = package_changeset(repository, package, user, meta, owner)

    Multi.insert_or_update(
      multi,
      :package,
      fn %{reserved_packages: reserved_packages} ->
        validate_reserved_package(changeset, reserved_packages)
      end,
      force: true
    )
  end

  defp create_release(
         multi,
         package,
         user,
         inner_checksum,
         outer_checksum,
         meta,
         replace?,
         workload_identity
       ) do
    version = meta["version"]

    # Validate version manually to avoid an Ecto.Query.CastError exception
    # which would return an opaque 400 HTTP status
    case Version.parse(version) do
      {:ok, version} ->
        params = %{
          "app" => meta["app"],
          "version" => version,
          "requirements" => normalize_requirements(meta["requirements"]),
          "meta" => meta
        }

        release = package && Repo.get_by(assoc(package, :releases), version: version)

        multi
        |> Multi.insert_or_update(:release, fn changes ->
          %{package: package, reserved_packages: reserved_packages} = changes

          changeset =
            if release do
              %{release | package: package}
              |> preload([:requirements, :publisher])
              |> Release.update(
                user,
                params,
                inner_checksum,
                outer_checksum,
                replace?,
                workload_identity
              )
            else
              Release.build(
                package,
                user,
                params,
                inner_checksum,
                outer_checksum,
                replace?,
                workload_identity
              )
            end

          validate_reserved_version(changeset, reserved_packages)
        end)
        |> Multi.run(:action, fn _, _ -> {:ok, if(release, do: :update, else: :insert)} end)

      :error ->
        params = %{version: Hexpm.Version}
        change = Ecto.Changeset.cast({%{}, params}, %{version: version}, ~w(version)a)
        Ecto.Multi.error(multi, :version, change)
    end
  end

  defp release_count(repo, %{release: release}) do
    {:ok, repo.aggregate(assoc(release.package, :releases), :count)}
  end

  defp maybe_delete_package(repo, %{release_count: release_count, release: release}) do
    if release_count == 0 do
      release.package
      |> Package.delete()
      |> repo.delete()
    else
      repo.update(Ecto.Changeset.change(release.package, []), force: true)
    end
  end

  defp email_package_owners(package, release, publisher) do
    owners =
      Hexpm.Repo.all(assoc(package, :owners))
      |> Hexpm.Repo.preload([:emails, organization: [users: :emails]])
      |> Enum.filter(&OptionalEmails.allowed?(&1, :package_published))

    if owners != [] do
      owners
      |> Emails.package_published(publisher, package.name, release.version)
      |> Mailer.deliver!()
    end
  end

  defp reserved_packages(repository, %{"name" => name}) when is_binary(name) do
    from(
      r in "reserved_packages",
      where: r.repository_id == ^repository.id,
      where: r.name == ^name,
      select: r.version
    )
    |> Repo.all()
    |> Enum.map(fn version ->
      if version do
        {:ok, version} = Version.parse(version)
        version
      end
    end)
  end

  defp reserved_packages(_repository, _meta) do
    []
  end

  defp validate_reserved_package(changeset, reserved) do
    if nil in reserved do
      validate_exclusion(changeset, :name, [get_field(changeset, :name)])
    else
      changeset
    end
  end

  defp validate_reserved_version(changeset, reserved) do
    validate_exclusion(changeset, :version, reserved)
  end

  defp audit_publish(multi, audit_data) do
    audit(multi, audit_data, "release.publish", fn %{package: pkg, release: rel} -> {pkg, rel} end)
  end

  defp audit_revert(multi, audit_data, package, release) do
    audit(multi, audit_data, "release.revert", {package, release})
  end

  defp audit_retire(multi, audit_data, package) do
    audit(multi, audit_data, "release.retire", fn %{release: rel} -> {package, rel} end)
  end

  defp audit_unretire(multi, audit_data, package) do
    audit(multi, audit_data, "release.unretire", fn %{release: rel} -> {package, rel} end)
  end

  defp normalize_requirements(requirements) when is_map(requirements) do
    Enum.map(requirements, fn
      {name, map} when is_map(map) ->
        Map.put(map, "name", name)

      other ->
        other
    end)
  end

  defp normalize_requirements(requirements), do: requirements

  defp parse_version(%Version{} = version), do: version
  defp parse_version(version), do: Version.parse!(version)

  defp preload_field(release, :requirements), do: {:requirements, Release.requirements(release)}

  defp preload_field(release, :downloads),
    do: {:downloads, ReleaseDownloadBreakdown.release(release)}

  defp preload_field(_release, :publisher), do: {:publisher, [:emails, :organization]}

  defp preload_field(_release, :security_advisories),
    do: {:security_advisories, [:references, :affected_versions]}
end
