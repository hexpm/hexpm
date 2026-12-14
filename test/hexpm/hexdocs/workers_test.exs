defmodule Hexpm.Hexdocs.WorkersTest do
  use Hexpm.DataCase, async: false
  use Oban.Testing, repo: Hexpm.RepoBase

  alias Hexpm.Hexdocs.Workers
  alias Hexpm.Repository.{ReleaseDocLinks, Releases}

  defmodule ReplacingStore do
    @behaviour Hexpm.Store.Behaviour

    defdelegate list_prefixes(bucket, prefix), to: Hexpm.Store.Memory

    defdelegate list_direct_objects(bucket, prefix), to: Hexpm.Store.Memory
    @replacement_key {__MODULE__, :replacement}

    defdelegate list_objects(bucket, prefix), to: Hexpm.Store.Memory
    defdelegate get(bucket, key, opts), to: Hexpm.Store.Memory
    defdelegate size(bucket, key), to: Hexpm.Store.Memory
    defdelegate stream(bucket, key), to: Hexpm.Store.Memory
    defdelegate put(bucket, key, body, opts), to: Hexpm.Store.Memory
    defdelegate put_file(bucket, key, path, opts), to: Hexpm.Store.Memory
    defdelegate delete(bucket, key), to: Hexpm.Store.Memory
    defdelegate delete_many(bucket, keys), to: Hexpm.Store.Memory

    # Serves the object once and then replaces it, so a job unpacks one
    # archive and finds another when it checks the store afterwards.
    def get_to_file(bucket, key, path, opts) do
      result = Hexpm.Store.Memory.get_to_file(bucket, key, path, opts)

      case :persistent_term.get(@replacement_key, nil) do
        {^key, body} ->
          :persistent_term.erase(@replacement_key)
          Hexpm.Store.Memory.put(bucket, key, body, [])

        _other ->
          :ok
      end

      result
    end

    def replace_after_read(key, body), do: :persistent_term.put(@replacement_key, {key, body})
    def clear, do: :persistent_term.erase(@replacement_key)
  end

  defmodule PublishingStore do
    @behaviour Hexpm.Store.Behaviour

    defdelegate list_prefixes(bucket, prefix), to: Hexpm.Store.Memory

    defdelegate list_direct_objects(bucket, prefix), to: Hexpm.Store.Memory
    @hook_key {__MODULE__, :after_read}

    defdelegate list_objects(bucket, prefix), to: Hexpm.Store.Memory
    defdelegate get(bucket, key, opts), to: Hexpm.Store.Memory
    defdelegate size(bucket, key), to: Hexpm.Store.Memory
    defdelegate stream(bucket, key), to: Hexpm.Store.Memory
    defdelegate put(bucket, key, body, opts), to: Hexpm.Store.Memory
    defdelegate put_file(bucket, key, path, opts), to: Hexpm.Store.Memory
    defdelegate delete(bucket, key), to: Hexpm.Store.Memory
    defdelegate delete_many(bucket, keys), to: Hexpm.Store.Memory

    # Runs a hook once after the archive is read, standing in for another
    # release being published while the job is unpacking.
    def get_to_file(bucket, key, path, opts) do
      result = Hexpm.Store.Memory.get_to_file(bucket, key, path, opts)

      case :persistent_term.get(@hook_key, nil) do
        {^key, hook} ->
          :persistent_term.erase(@hook_key)
          hook.()

        _other ->
          :ok
      end

      result
    end

    def after_read(key, hook), do: :persistent_term.put(@hook_key, {key, hook})
    def clear, do: :persistent_term.erase(@hook_key)
  end

  defmodule FailingStore do
    @behaviour Hexpm.Store.Behaviour

    defdelegate list_prefixes(bucket, prefix), to: Hexpm.Store.Memory

    defdelegate list_direct_objects(bucket, prefix), to: Hexpm.Store.Memory
    @failing_key {__MODULE__, :failing}

    defdelegate list_objects(bucket, prefix), to: Hexpm.Store.Memory
    defdelegate get(bucket, key, opts), to: Hexpm.Store.Memory
    defdelegate size(bucket, key), to: Hexpm.Store.Memory
    defdelegate stream(bucket, key), to: Hexpm.Store.Memory
    defdelegate get_to_file(bucket, key, path, opts), to: Hexpm.Store.Memory

    def put_file(bucket, key, path, opts) do
      if key == :persistent_term.get(@failing_key, nil), do: raise("store down")
      Hexpm.Store.Memory.put_file(bucket, key, path, opts)
    end

    defdelegate delete(bucket, key), to: Hexpm.Store.Memory
    defdelegate delete_many(bucket, keys), to: Hexpm.Store.Memory

    def put(bucket, key, body, opts) do
      if key == :persistent_term.get(@failing_key, nil), do: raise("store down")
      Hexpm.Store.Memory.put(bucket, key, body, opts)
    end

    def fail_on(key), do: :persistent_term.put(@failing_key, key)
    def clear, do: :persistent_term.erase(@failing_key)
  end

  describe "documentation link index" do
    setup do
      package = insert(:package, docs_updated_at: DateTime.utc_now())
      release = insert(:release, package: package, version: "1.0.0", has_docs: true)
      key = "docs/#{package.name}-1.0.0.tar.gz"
      tar = create_docs_tar([{"old.html", "old"}])
      Hexpm.Store.put(:repo_bucket, key, tar)
      %{package: package, release: release, key: key, tar: tar}
    end

    test "an upload indexes a release after a backfill skips unpublished pages", %{
      release: release,
      key: key,
      tar: tar
    } do
      assert {:cancel, :missing_published_docs} =
               perform_job(Workers.BackfillLinks, %{release_id: release.id})

      refute Releases.doc_links(release.id)
      assert :ok = perform_job(Workers.Upload, %{key: key})
      assert Repo.get!(ReleaseDocLinks, release.id).checksum == :crypto.hash(:sha256, tar)
      assert Releases.doc_links(release.id)["pages"] == ["old.html"]
    end

    test "upload replaces pages and a stale deletion restores the published index", %{
      release: release,
      key: key,
      tar: tar
    } do
      assert :ok = perform_job(Workers.Upload, %{key: key})
      assert Repo.get!(ReleaseDocLinks, release.id).checksum == :crypto.hash(:sha256, tar)
      assert Releases.doc_links(release.id)["pages"] == ["old.html"]

      new = create_docs_tar([{"new.html", "new"}])
      Hexpm.Store.put(:repo_bucket, key, new)
      assert :ok = perform_job(Workers.Upload, %{key: key})
      assert Repo.get!(ReleaseDocLinks, release.id).checksum == :crypto.hash(:sha256, new)
      assert Releases.doc_links(release.id)["pages"] == ["new.html"]
      assert :ok = perform_job(Workers.Delete, %{key: key})
      assert Releases.doc_links(release.id)["pages"] == ["new.html"]

      Ecto.Changeset.change(release, has_docs: false) |> Repo.update!()
      assert :ok = perform_job(Workers.Delete, %{key: key})
      refute Releases.doc_links(release.id)
      assert :ok = perform_job(Workers.BackfillLinks, %{release_id: release.id})
      refute Releases.doc_links(release.id)
    end

    @tag :capture_log
    test "failed versioned upload leaves the previous index in place", %{
      package: package,
      release: release,
      key: key
    } do
      assert :ok = perform_job(Workers.Upload, %{key: key})
      Hexpm.Store.put(:repo_bucket, key, create_docs_tar([{"new.html", "new"}]))
      app_env(:hexpm, :docs_bucket, {FailingStore, "docs_bucket"})
      on_exit(&FailingStore.clear/0)
      FailingStore.fail_on("#{package.name}/1.0.0/new.html")
      trap_exit? = Process.flag(:trap_exit, true)

      try do
        assert_raise RuntimeError, ~r/store down/, fn ->
          perform_job(Workers.Upload, %{key: key})
        end
      after
        Process.flag(:trap_exit, trap_exit?)
      end

      assert Releases.doc_links(release.id)["pages"] == ["old.html"]
      Repo.delete!(Repo.get!(ReleaseDocLinks, release.id))

      assert {:cancel, :missing_published_docs} =
               perform_job(Workers.BackfillLinks, %{release_id: release.id})

      refute Releases.doc_links(release.id)
    end

    test "backfill accepts a published guide dated before the matching archive", %{
      package: package,
      release: release,
      key: key
    } do
      html = guide_page(package, "guide.md")
      tar = create_docs_tar([{"guide.html", html}])
      Hexpm.Store.put(:repo_bucket, key, tar)
      archive = Hexpm.Store.object(:repo_bucket, key)
      Hexpm.Store.Memory.written_at(DateTime.add(archive.last_modified, -15, :millisecond))
      served = Hexpm.Hexdocs.FileRewriter.run("guide.html", html)
      Hexpm.Store.put(:docs_bucket, "#{package.name}/1.0.0/guide.html", served)

      assert :ok = perform_job(Workers.BackfillLinks, %{release_id: release.id})
      assert Releases.doc_links(release.id)["guides"] == %{"guide.md" => "guide.html"}
      assert Repo.get!(ReleaseDocLinks, release.id).checksum == :crypto.hash(:sha256, tar)
    end

    test "backfill ignores missing files outside the link index", %{
      package: package,
      release: release,
      key: key
    } do
      tar = create_docs_tar([{"index.html", "page"}, {"assets/logo.png", "logo"}])
      Hexpm.Store.put(:repo_bucket, key, tar)
      Hexpm.Store.put(:docs_bucket, "#{package.name}/1.0.0/index.html", "page")

      assert :ok = perform_job(Workers.BackfillLinks, %{release_id: release.id})
      assert Releases.doc_links(release.id)["pages"] == ["index.html"]
    end

    test "backfill requires every indexed page and checks guide changes at reused paths",
         %{package: package, release: release, key: key} do
      args = %{release_id: release.id}
      path = "#{package.name}/1.0.0/old.html"

      missing = fn ->
        assert {:cancel, :missing_published_docs} = perform_job(Workers.BackfillLinks, args)

        refute Releases.doc_links(release.id)
      end

      missing.()
      refute Hexpm.Store.get(:docs_bucket, path)
      Hexpm.Store.put(:docs_bucket, path, "old")

      replacement = guide_page(package, "replacement.md")
      tar = create_docs_tar([{"old.html", replacement}, {"index.html", "index"}])
      Hexpm.Store.put(:repo_bucket, key, tar)
      index = "#{package.name}/1.0.0/index.html"
      Hexpm.Store.put(:docs_bucket, index, "index")

      assert_raise RuntimeError, ~r/Versioned documentation/, fn ->
        perform_job(Workers.BackfillLinks, args)
      end

      refute Releases.doc_links(release.id)
      assert Hexpm.Store.get(:docs_bucket, path) == "old"

      Hexpm.Store.put(:docs_bucket, path, replacement)
      Hexpm.Store.delete(:docs_bucket, index)
      missing.()

      Hexpm.Store.put(:docs_bucket, index, "index")
      assert :ok = perform_job(Workers.BackfillLinks, args)
      assert Releases.doc_links(release.id)["guides"] == %{"replacement.md" => "old.html"}
      assert Enum.sort(Releases.doc_links(release.id)["pages"]) == ["index.html", "old.html"]
      Hexpm.Store.delete(:repo_bucket, key)
      assert :ok = perform_job(Workers.BackfillLinks, args)
      Repo.delete!(release)
      refute Releases.doc_links(release.id)
    end

    test "a late write from the previous archive can't confirm a replacement guide", %{
      package: package,
      release: release,
      key: key
    } do
      new = create_docs_tar([{"guide.html", guide_page(package, "NEW.md")}])
      Hexpm.Store.put(:repo_bucket, key, new)

      Hexpm.Store.put(
        :docs_bucket,
        "#{package.name}/1.0.0/guide.html",
        guide_page(package, "OLD.md")
      )

      assert_raise RuntimeError, ~r/Versioned documentation/, fn ->
        perform_job(Workers.BackfillLinks, %{release_id: release.id})
      end

      refute Releases.doc_links(release.id)
      assert :ok = perform_job(Workers.Upload, %{key: key})
      assert Hexpm.Store.get(:docs_bucket, "#{package.name}/1.0.0/guide.html") =~ "plausible"
      assert :ok = perform_job(Workers.BackfillLinks, %{release_id: release.id})
      assert Releases.doc_links(release.id)["guides"] == %{"NEW.md" => "guide.html"}
    end

    test "backfill checks the published manifest when only its contents change", %{
      package: package,
      release: release,
      key: key
    } do
      manifest = ~s({"version":1,"guides":{"NEW.md":"guide.html"}})
      new = create_docs_tar([{"guide.html", "page"}, {"hexdocs-links.json", manifest}])
      Hexpm.Store.put(:repo_bucket, key, new)
      Hexpm.Store.put(:docs_bucket, "#{package.name}/1.0.0/guide.html", "page")

      assert {:cancel, :missing_published_docs} =
               perform_job(Workers.BackfillLinks, %{release_id: release.id})

      refute Releases.doc_links(release.id)
      Hexpm.Store.put(:docs_bucket, "#{package.name}/1.0.0/hexdocs-links.json", "{}")

      assert_raise RuntimeError, ~r/Versioned documentation/, fn ->
        perform_job(Workers.BackfillLinks, %{release_id: release.id})
      end

      refute Releases.doc_links(release.id)
      assert :ok = perform_job(Workers.Upload, %{key: key})
      assert Releases.doc_links(release.id)["guides"] == %{"NEW.md" => "guide.html"}
    end

    test "promoting a replacement refreshes the fallback release's existing index", %{
      package: package,
      release: release,
      key: key
    } do
      assert :ok = perform_job(Workers.Upload, %{key: key})
      assert Releases.doc_links(release.id)["pages"] == ["old.html"]

      insert(:release, package: package, version: "2.0.0", has_docs: false)
      new = create_docs_tar([{"new.html", "new"}])
      Hexpm.Store.put(:repo_bucket, key, new)
      assert :ok = perform_job(Workers.Delete, %{key: "docs/#{package.name}-2.0.0.tar.gz"})
      assert Hexpm.Store.get(:docs_bucket, "#{package.name}/1.0.0/new.html") == "new"
      assert Releases.doc_links(release.id)["pages"] == ["new.html"]
      assert Repo.get!(ReleaseDocLinks, release.id).checksum == :crypto.hash(:sha256, new)
    end

    test "private backfill checks the repository's versioned prefix" do
      repository = insert(:repository)
      package = insert(:package, repository_id: repository.id)
      release = insert(:release, package: package, version: "1.0.0", has_docs: true)
      key = Hexpm.Hexdocs.Bucket.archive_key(repository.name, package.name, release.version)
      Hexpm.Store.put(:repo_bucket, key, create_docs_tar([{"index.html", "private"}]))
      Hexpm.Store.put(:docs_bucket, "#{package.name}/1.0.0/index.html", "public")

      assert {:cancel, :missing_published_docs} =
               perform_job(Workers.BackfillLinks, %{release_id: release.id})

      refute Releases.doc_links(release.id)

      Hexpm.Store.put(
        :docs_private_bucket,
        "#{repository.name}/#{package.name}/1.0.0/index.html",
        "private"
      )

      assert :ok = perform_job(Workers.BackfillLinks, %{release_id: release.id})
      assert Releases.doc_links(release.id)["pages"] == ["index.html"]
    end

    test "backfill rechecks the checksum under the lock", %{release: release, key: key} do
      app_env(:hexpm, :repo_bucket, {ReplacingStore, "repo_bucket"})
      on_exit(&ReplacingStore.clear/0)
      ReplacingStore.replace_after_read(key, create_docs_tar([{"new.html", "new"}]))
      assert {:snooze, 15} = perform_job(Workers.BackfillLinks, %{release_id: release.id})
      refute Releases.doc_links(release.id)
      assert :ok = perform_job(Workers.Upload, %{key: key})
      assert Releases.doc_links(release.id)["pages"] == ["new.html"]
    end

    test "a delayed backfill leaves a replacement untouched", %{release: release, key: key} do
      app_env(:hexpm, :repo_bucket, {PublishingStore, "repo_bucket"})
      on_exit(&PublishingStore.clear/0)

      PublishingStore.after_read(key, fn ->
        Hexpm.Store.put(:repo_bucket, key, create_docs_tar([{"new.html", "new"}]))
        :ok = perform_job(Workers.Upload, %{key: key})
        :ok = perform_job(Workers.BackfillLinks, %{release_id: release.id})
      end)

      assert :ok = perform_job(Workers.BackfillLinks, %{release_id: release.id})
      assert Releases.doc_links(release.id)["pages"] == ["new.html"]
    end

    test "a delayed backfill cannot restore deleted docs", %{release: release, key: key} do
      app_env(:hexpm, :repo_bucket, {PublishingStore, "repo_bucket"})
      on_exit(&PublishingStore.clear/0)

      PublishingStore.after_read(key, fn ->
        Ecto.Changeset.change(release, has_docs: false) |> Repo.update!()
        :ok = perform_job(Workers.Delete, %{key: key})
      end)

      assert :ok = perform_job(Workers.BackfillLinks, %{release_id: release.id})
      refute Releases.doc_links(release.id)
    end

    test "page requests and operator scans use the same Oban uniqueness lock", %{release: release} do
      job = Workers.BackfillLinks.enqueue_on_demand(release.id)
      scan = Workers.BackfillLinks.new(%{release_id: release.id})

      assert job.unique == Ecto.Changeset.get_change(scan, :unique)
      assert %Oban.Job{conflict?: true} = Oban.insert!(scan)
    end

    test "scan selects default releases with Markdown and skips completed rows", %{
      package: package,
      release: release
    } do
      other = insert(:package)
      pre = insert(:release, package: other, version: "1.0.0-rc.1", has_docs: true)
      insert(:release, package: package, version: "2.0.0-rc.1", has_docs: true)

      for {pkg, version} <- [{package, "1.0.0"}, {package, "2.0.0-rc.1"}, {other, "1.0.0-rc.1"}] do
        Releases.put_doc_files("hexpm", pkg.name, version, ["CHANGELOG.MD"])
      end

      assert Releases.missing_doc_links(0, 10) == [release.id, pre.id]
      assert :ok = perform_job(Workers.Upload, %{key: "docs/#{package.name}-1.0.0.tar.gz"})
      assert Releases.missing_doc_links(0, 10) == [pre.id]
      Releases.put_doc_files("hexpm", other.name, "1.0.0-rc.1", ["README.txt"])
      assert Releases.missing_doc_links(0, 10) == []
    end
  end

  test "decides which version is the latest when it writes, not when it starts" do
    package = insert(:package, name: "racing_docs", docs_updated_at: DateTime.utc_now())
    insert(:release, package: package, version: "1.0.0", has_docs: true)
    key = "docs/#{package.name}-1.0.0.tar.gz"
    Hexpm.Store.put(:repo_bucket, key, create_docs_tar([{"index.html", "1.0.0"}]))

    app_env(:hexpm, :repo_bucket, {PublishingStore, "repo_bucket"})
    on_exit(&PublishingStore.clear/0)

    PublishingStore.after_read(key, fn ->
      insert(:release, package: package, version: "2.0.0", has_docs: true)
    end)

    assert :ok = perform_job(Workers.Upload, %{key: key})

    assert Hexpm.Store.get(:docs_bucket, "#{package.name}/1.0.0/index.html") =~ "1.0.0"
    refute Hexpm.Store.get(:docs_bucket, "#{package.name}/index.html")
  end

  test "a docs revert during an upload leaves nothing behind" do
    package = insert(:package, name: "reverted_docs", docs_updated_at: DateTime.utc_now())
    release = insert(:release, package: package, version: "1.0.0", has_docs: true)
    key = "docs/#{package.name}-1.0.0.tar.gz"
    Hexpm.Store.put(:repo_bucket, key, create_docs_tar([{"index.html", "1.0.0"}]))

    app_env(:hexpm, :repo_bucket, {PublishingStore, "repo_bucket"})
    on_exit(&PublishingStore.clear/0)

    PublishingStore.after_read(key, fn ->
      Ecto.Changeset.change(release, has_docs: false) |> Repo.update!()
      Hexpm.Store.delete(:repo_bucket, key)
    end)

    assert :ok = perform_job(Workers.Upload, %{key: key})

    refute Hexpm.Store.get(:docs_bucket, "#{package.name}/1.0.0/index.html")
    refute Hexpm.Store.get(:docs_bucket, "#{package.name}/index.html")
    assert all_enqueued(worker: Hexpm.CDN.PurgeWorker) == []
  end

  test "the purges of finished writes survive a failure later in the upload" do
    package = insert(:package, name: "half_uploaded_docs", docs_updated_at: DateTime.utc_now())
    insert(:release, package: package, version: "1.0.0", has_docs: true)
    key = "docs/#{package.name}-1.0.0.tar.gz"
    Hexpm.Store.put(:repo_bucket, key, create_docs_tar([{"index.html", "1.0.0"}]))

    app_env(:hexpm, :docs_bucket, {FailingStore, "docs_bucket"})
    on_exit(&FailingStore.clear/0)
    FailingStore.fail_on("#{package.name}/sitemap.xml")

    assert_raise RuntimeError, "store down", fn -> perform_job(Workers.Upload, %{key: key}) end

    assert Hexpm.Store.get(:docs_bucket, "#{package.name}/index.html") =~ "1.0.0"

    assert_enqueued(
      worker: Hexpm.CDN.PurgeWorker,
      args: %{"keys" => ["docspage/#{package.name}/1.0.0"]}
    )

    assert_enqueued(
      worker: Hexpm.CDN.PurgeWorker,
      args: %{"keys" => ["docspage/#{package.name}"]}
    )
  end

  test "a sitemap job for an older version leaves the latest sitemap alone" do
    package = insert(:package, name: "sitemap_older_docs", docs_updated_at: DateTime.utc_now())
    insert(:release, package: package, version: "1.0.0", has_docs: true)
    insert(:release, package: package, version: "2.0.0", has_docs: true)
    key = "docs/#{package.name}-1.0.0.tar.gz"
    Hexpm.Store.put(:repo_bucket, key, create_docs_tar([{"index.html", "1.0.0"}]))
    Hexpm.Store.put(:docs_bucket, "#{package.name}/sitemap.xml", "latest sitemap", [])

    assert :ok = perform_job(Workers.Sitemap, %{key: key})

    assert Hexpm.Store.get(:docs_bucket, "#{package.name}/sitemap.xml") == "latest sitemap"
  end

  test "upload and delete are repeatable for public documentation" do
    package = insert(:package, name: "worker_docs", docs_updated_at: DateTime.utc_now())
    release = insert(:release, package: package, version: "1.0.0", has_docs: true)
    key = "docs/#{package.name}-#{release.version}.tar.gz"

    Hexpm.Store.put(
      :repo_bucket,
      key,
      create_docs_tar([{"index.html", "<html><head></head></html>"}])
    )

    assert :ok = perform_job(Workers.Upload, %{key: key})
    assert :ok = perform_job(Workers.Upload, %{key: key})
    assert Hexpm.Store.get(:docs_bucket, "#{package.name}/index.html") =~ "plausible"
    assert Hexpm.Store.get(:docs_bucket, "#{package.name}/1.0.0/index.html") =~ "plausible"

    Ecto.Changeset.change(release, has_docs: false) |> Repo.update!()
    assert :ok = perform_job(Workers.Delete, %{key: key})
    assert :ok = perform_job(Workers.Delete, %{key: key})
    assert Hexpm.Store.get(:docs_bucket, "#{package.name}/index.html") == nil
  end

  test "a stale delete event restores docs that still exist" do
    package = insert(:package, name: "stale_delete_docs", docs_updated_at: DateTime.utc_now())
    release = insert(:release, package: package, version: "1.0.0", has_docs: true)
    key = "docs/#{package.name}-#{release.version}.tar.gz"

    Hexpm.Store.put(
      :repo_bucket,
      key,
      create_docs_tar([{"index.html", "<html><head></head></html>"}])
    )

    assert :ok = perform_job(Workers.Delete, %{key: key})
    assert Hexpm.Store.get(:docs_bucket, "#{package.name}/index.html") =~ "plausible"
    assert Hexpm.Store.get(:docs_bucket, "#{package.name}/1.0.0/index.html") =~ "plausible"
  end

  test "upload and delete verify the purged pages through their index.html" do
    package = insert(:package, name: "verified_docs", docs_updated_at: DateTime.utc_now())
    release = insert(:release, package: package, version: "1.0.0", has_docs: true)
    key = "docs/#{package.name}-#{release.version}.tar.gz"

    Hexpm.Store.put(
      :repo_bucket,
      key,
      create_docs_tar([{"index.html", "<html><head></head></html>"}, {"a.html", "a"}])
    )

    assert :ok = perform_job(Workers.Upload, %{key: key})

    index = Hexpm.Store.get(:docs_bucket, "#{package.name}/1.0.0/index.html")
    etag = ~s("#{Base.encode16(:crypto.hash(:md5, index), case: :lower)}")

    assert purge_args(["docspage/verified_docs/1.0.0"]) == %{
             "service" => "fastly_hexdocs",
             "keys" => ["docspage/verified_docs/1.0.0"],
             "verify" => [
               %{"url" => "http://verified-docs.localhost:5002/1.0.0/index.html", "etag" => etag}
             ]
           }

    assert purge_args(["docspage/verified_docs"]) == %{
             "service" => "fastly_hexdocs",
             "keys" => ["docspage/verified_docs"],
             "verify" => [
               %{"url" => "http://verified-docs.localhost:5002/index.html", "etag" => etag}
             ]
           }

    keys = ["docspage/verified_docs", "docspage/verified_docs/1.0.0"]

    Ecto.Changeset.change(release, has_docs: false) |> Repo.update!()
    assert :ok = perform_job(Workers.Delete, %{key: key})

    assert purge_args(keys) == %{
             "service" => "fastly_hexdocs",
             "keys" => keys,
             "verify" => [
               %{"url" => "http://verified-docs.localhost:5002/1.0.0/index.html", "etag" => nil},
               %{"url" => "http://verified-docs.localhost:5002/index.html", "etag" => nil}
             ]
           }
  end

  test "delete verifies the pages of a package with capitals in its name on the apex" do
    package = insert(:package, name: "verifiedDocs", docs_updated_at: DateTime.utc_now())
    release = insert(:release, package: package, version: "1.0.0", has_docs: true)
    key = "docs/#{package.name}-#{release.version}.tar.gz"

    Hexpm.Store.put(
      :repo_bucket,
      key,
      create_docs_tar([{"index.html", "<html><head></head></html>"}])
    )

    assert :ok = perform_job(Workers.Upload, %{key: key})

    keys = ["docspage/verifiedDocs", "docspage/verifiedDocs/1.0.0"]

    Ecto.Changeset.change(release, has_docs: false) |> Repo.update!()
    assert :ok = perform_job(Workers.Delete, %{key: key})

    assert purge_args(keys) == %{
             "service" => "fastly_hexdocs",
             "keys" => keys,
             "verify" => [
               %{"url" => "http://localhost:5002/verifiedDocs/1.0.0/index.html", "etag" => nil},
               %{"url" => "http://localhost:5002/verifiedDocs/index.html", "etag" => nil}
             ]
           }
  end

  test "upload succeeds for archives with write-protected file modes" do
    package = insert(:package, name: "readonly_docs", docs_updated_at: DateTime.utc_now())
    release = insert(:release, package: package, version: "1.0.0", has_docs: true)
    key = "docs/#{package.name}-#{release.version}.tar.gz"

    Hexpm.Store.put(
      :repo_bucket,
      key,
      create_docs_tar([{"index.html", "<html><head></head></html>"}], 0o000)
    )

    assert :ok = perform_job(Workers.Upload, %{key: key})
    assert Hexpm.Store.get(:docs_bucket, "#{package.name}/index.html") =~ "plausible"
  end

  test "search succeeds for archives without search data" do
    package = insert(:package, name: "search_docs")
    release = insert(:release, package: package, version: "1.0.0", has_docs: true)
    key = "docs/#{package.name}-#{release.version}.tar.gz"
    Hexpm.Store.put(:repo_bucket, key, create_docs_tar([{"index.html", "docs"}]))

    use_search_mock(fn ->
      expect(Hexpm.Hexdocs.Search.Mock, :delete, fn name, version ->
        assert name == package.name
        assert version == release.version
        :ok
      end)

      assert :ok = perform_job(Workers.Search, %{key: key})
      verify!()
    end)
  end

  test "search removes stale entries when replacement search data is empty" do
    package = insert(:package, name: "empty_search_docs")
    release = insert(:release, package: package, version: "1.0.0", has_docs: true)
    key = "docs/#{package.name}-#{release.version}.tar.gz"

    Hexpm.Store.put(
      :repo_bucket,
      key,
      create_docs_tar([{"search_data-#{package.name}.js", ~s(searchData={"items":[]})}])
    )

    use_search_mock(fn ->
      expect(Hexpm.Hexdocs.Search.Mock, :delete, fn name, version ->
        assert name == package.name
        assert version == release.version
        :ok
      end)

      assert :ok = perform_job(Workers.Search, %{key: key})
      verify!()
    end)
  end

  @tag :capture_log
  test "search preserves existing entries when replacement search items are missing or null" do
    for {kind, data} <- [
          {"missing", %{}},
          {"null", %{"items" => nil}}
        ] do
      package = insert(:package, name: "#{kind}_search_docs")
      release = insert(:release, package: package, version: "1.0.0", has_docs: true)
      key = "docs/#{package.name}-#{release.version}.tar.gz"

      Hexpm.Store.put(
        :repo_bucket,
        key,
        create_docs_tar([{"search_data-#{package.name}.js", "searchData=" <> JSON.encode!(data)}])
      )

      use_search_mock(fn ->
        assert :ok = perform_job(Workers.Search, %{key: key})
      end)
    end
  end

  test "search preserves existing entries when replacement search data is malformed" do
    package = insert(:package, name: "malformed_search_docs")
    release = insert(:release, package: package, version: "1.0.0", has_docs: true)
    key = "docs/#{package.name}-#{release.version}.tar.gz"

    Hexpm.Store.put(
      :repo_bucket,
      key,
      create_docs_tar([{"search_data-#{package.name}.js", "searchData=not-json"}])
    )

    use_search_mock(fn ->
      assert_raise RuntimeError, ~r/Failed to decode search data json/, fn ->
        perform_job(Workers.Search, %{key: key})
      end
    end)
  end

  @tag :capture_log
  test "search snoozes when the search index rejects the write" do
    package = insert(:package, name: "rejected_search_docs")
    release = insert(:release, package: package, version: "1.0.0", has_docs: true)
    key = "docs/#{package.name}-#{release.version}.tar.gz"

    search_data =
      ~s(searchData={"items":[{"type":"module","ref":"A.html","title":"A","doc":"A module"}]})

    Hexpm.Store.put(
      :repo_bucket,
      key,
      create_docs_tar([{"search_data-#{package.name}.js", search_data}])
    )

    use_search_mock(fn ->
      expect(Hexpm.Hexdocs.Search.Mock, :delete, fn _name, _version -> :ok end)

      expect(Hexpm.Hexdocs.Search.Mock, :index, fn _name, _version, _proglang, _items ->
        raise Hexpm.Hexdocs.Search.WriteRejectedError, message: "out of memory"
      end)

      assert {:snooze, 300} = perform_job(Workers.Search, %{key: key})
    end)
  end

  test "search leaves a package with search disabled out of the index" do
    package = insert(:package, name: "unsearched_docs", search_disabled_at: DateTime.utc_now())
    release = insert(:release, package: package, version: "1.0.0", has_docs: true)
    key = "docs/#{package.name}-#{release.version}.tar.gz"

    search_data =
      ~s(searchData={"items":[{"type":"module","ref":"A.html","title":"A","doc":"A module"}]})

    Hexpm.Store.put(
      :repo_bucket,
      key,
      create_docs_tar([{"search_data-#{package.name}.js", search_data}])
    )

    # The mock has no expectations, so any index or delete call raises.
    use_search_mock(fn ->
      assert :ok = perform_job(Workers.Search, %{key: key})
    end)
  end

  test "delete search removes the version while search is disabled" do
    package = insert(:package, name: "removed_search", search_disabled_at: DateTime.utc_now())

    use_search_mock(fn ->
      expect(Hexpm.Hexdocs.Search.Mock, :delete, fn name, version ->
        assert name == package.name
        assert version == "1.0.0"
        :ok
      end)

      assert :ok = perform_job(Workers.DeleteSearch, %{package: package.name, version: "1.0.0"})
      verify!()
    end)
  end

  test "delete search leaves the version once search is enabled again" do
    package = insert(:package, name: "restored_search")

    use_search_mock(fn ->
      assert :ok = perform_job(Workers.DeleteSearch, %{package: package.name, version: "1.0.0"})
    end)
  end

  test "deleting latest docs promotes rewritten fallback docs" do
    package = insert(:package, name: "promoted_docs", docs_updated_at: DateTime.utc_now())
    fallback = insert(:release, package: package, version: "1.0.0", has_docs: true)
    removed = insert(:release, package: package, version: "2.0.0", has_docs: false)
    fallback_key = "docs/#{package.name}-#{fallback.version}.tar.gz"
    removed_key = "docs/#{package.name}-#{removed.version}.tar.gz"

    html =
      ~s(<html><head><link rel="canonical" href="https://hexdocs.pm/promoted_docs/"></head></html>)

    Hexpm.Store.put(:repo_bucket, fallback_key, create_docs_tar([{"index.html", html}]))
    Hexpm.Store.put(:docs_bucket, "#{package.name}/index.html", "removed latest")

    assert :ok = perform_job(Workers.Delete, %{key: removed_key})
    promoted = Hexpm.Store.get(:docs_bucket, "#{package.name}/index.html")
    assert promoted =~ "plausible"
    refute promoted =~ "canonical"
  end

  test "deleting latest docs retries when the fallback archive is missing" do
    package = insert(:package, name: "missing_fallback", docs_updated_at: DateTime.utc_now())
    insert(:release, package: package, version: "1.0.0", has_docs: true)
    removed = insert(:release, package: package, version: "2.0.0", has_docs: false)
    removed_key = "docs/#{package.name}-#{removed.version}.tar.gz"

    assert_raise RuntimeError, ~r/Hexdocs archive not found in store/, fn ->
      perform_job(Workers.Delete, %{key: removed_key})
    end
  end

  test "sitemap lists indexable html pages at the package subdomain" do
    package = insert(:package, name: "sitemap_docs", docs_updated_at: DateTime.utc_now())
    release = insert(:release, package: package, version: "1.0.0", has_docs: true)
    key = "docs/#{package.name}-#{release.version}.tar.gz"

    Hexpm.Store.put(
      :repo_bucket,
      key,
      create_docs_tar([
        {"index.html", "docs"},
        {"asset.js", "js"},
        {"404.html", "missing"},
        {"search.html", "search"}
      ])
    )

    assert :ok = perform_job(Workers.Sitemap, %{key: key})
    sitemap = Hexpm.Store.get(:docs_bucket, "#{package.name}/sitemap.xml")
    assert sitemap =~ "http://sitemap-docs.localhost:5002/index.html"
    refute sitemap =~ "asset.js"
    refute sitemap =~ "404.html"
    refute sitemap =~ "search.html"

    etag = ~s("#{Base.encode16(:crypto.hash(:md5, sitemap), case: :lower)}")

    assert purge_args(["sitemap/#{package.name}"]) == %{
             "service" => "fastly_hexdocs",
             "keys" => ["sitemap/#{package.name}"],
             "verify" => [
               %{"url" => "http://sitemap-docs.localhost:5002/sitemap.xml", "etag" => etag}
             ]
           }
  end

  test "malformed archives fail so Oban can retry" do
    key = "docs/malformed-1.0.0.tar.gz"
    Hexpm.Store.put(:repo_bucket, key, "not a tarball")

    assert_raise Hexpm.Hexdocs.Tar.UnpackError, fn ->
      perform_job(Workers.Search, %{key: key})
    end
  end

  test "upload snoozes when the archive changes while docs are uploading" do
    package = insert(:package, name: "replaced_docs", docs_updated_at: DateTime.utc_now())
    release = insert(:release, package: package, version: "1.0.0", has_docs: true)
    key = "docs/#{package.name}-#{release.version}.tar.gz"
    index = "<html><head></head></html>"

    Hexpm.Store.put(
      :repo_bucket,
      key,
      create_docs_tar([{"index.html", index}, {"old.html", "old"}])
    )

    use_replacing_store(key, create_docs_tar([{"index.html", index}, {"new.html", "new"}]))

    assert {:snooze, 15} = perform_job(Workers.Upload, %{key: key, generation: "0001"})
    assert Hexpm.Store.get(:docs_bucket, "#{package.name}/1.0.0/old.html") == nil
    assert Hexpm.Store.get(:docs_bucket, "#{package.name}/1.0.0/index.html") == nil

    assert :ok = perform_job(Workers.Upload, %{key: key, generation: "0002"})
    assert Hexpm.Store.get(:docs_bucket, "#{package.name}/1.0.0/old.html") == nil
    assert Hexpm.Store.get(:docs_bucket, "#{package.name}/1.0.0/new.html") =~ "new"
  end

  test "search snoozes when the archive changes while indexing" do
    package = insert(:package, name: "replaced_search_docs")
    release = insert(:release, package: package, version: "1.0.0", has_docs: true)
    key = "docs/#{package.name}-#{release.version}.tar.gz"
    Hexpm.Store.put(:repo_bucket, key, create_docs_tar([{"index.html", "old"}]))
    use_replacing_store(key, create_docs_tar([{"index.html", "new"}]))

    use_search_mock(fn ->
      expect(Hexpm.Hexdocs.Search.Mock, :delete, fn _name, _version -> :ok end)

      assert {:snooze, 15} = perform_job(Workers.Search, %{key: key, generation: "0001"})
    end)
  end

  test "deleting latest docs snoozes when the fallback archive changes while promoting" do
    package =
      insert(:package, name: "replaced_fallback_docs", docs_updated_at: DateTime.utc_now())

    fallback = insert(:release, package: package, version: "1.0.0", has_docs: true)
    removed = insert(:release, package: package, version: "2.0.0", has_docs: false)
    fallback_key = "docs/#{package.name}-#{fallback.version}.tar.gz"
    removed_key = "docs/#{package.name}-#{removed.version}.tar.gz"
    Hexpm.Store.put(:repo_bucket, fallback_key, create_docs_tar([{"index.html", "old"}]))
    Hexpm.Store.put(:docs_bucket, "#{package.name}/index.html", "removed latest")
    use_replacing_store(fallback_key, create_docs_tar([{"index.html", "new"}]))

    assert {:snooze, 15} = perform_job(Workers.Delete, %{key: removed_key, generation: "0001"})
    assert Hexpm.Store.get(:docs_bucket, "#{package.name}/index.html") =~ "old"

    assert :ok = perform_job(Workers.Delete, %{key: removed_key, generation: "0001"})
    assert Hexpm.Store.get(:docs_bucket, "#{package.name}/index.html") =~ "new"
  end

  test "deleting latest docs snoozes before promoting a fallback reverted during the download" do
    package =
      insert(:package, name: "reverted_fallback_docs", docs_updated_at: DateTime.utc_now())

    fallback = insert(:release, package: package, version: "1.0.0", has_docs: true)
    removed = insert(:release, package: package, version: "2.0.0", has_docs: false)
    fallback_key = "docs/#{package.name}-#{fallback.version}.tar.gz"
    removed_key = "docs/#{package.name}-#{removed.version}.tar.gz"
    Hexpm.Store.put(:repo_bucket, fallback_key, create_docs_tar([{"index.html", "fallback"}]))
    Hexpm.Store.put(:docs_bucket, "#{package.name}/index.html", "removed latest")

    app_env(:hexpm, :repo_bucket, {PublishingStore, "repo_bucket"})
    on_exit(&PublishingStore.clear/0)

    PublishingStore.after_read(fallback_key, fn ->
      Ecto.Changeset.change(fallback, has_docs: false) |> Repo.update!()
    end)

    assert {:snooze, 15} = perform_job(Workers.Delete, %{key: removed_key})
    assert Hexpm.Store.get(:docs_bucket, "#{package.name}/index.html") == "removed latest"
    assert all_enqueued(worker: Hexpm.CDN.PurgeWorker) == []
  end

  describe "package lock" do
    setup do
      previous = Application.fetch_env!(:hexpm, :skip_advisory_locks)
      Application.put_env(:hexpm, :skip_advisory_locks, false)
      on_exit(fn -> Application.put_env(:hexpm, :skip_advisory_locks, previous) end)

      package = insert(:package, name: "locked_docs", docs_updated_at: DateTime.utc_now())
      release = insert(:release, package: package, version: "1.0.0", has_docs: true)
      key = "docs/#{package.name}-#{release.version}.tar.gz"
      Hexpm.Store.put(:repo_bucket, key, create_docs_tar([{"index.html", "1.0.0"}]))
      %{package: package, release: release, key: key}
    end

    test "backfill snoozes while another job holds the package", %{
      package: package,
      release: release
    } do
      holder = hold_package(package.name)
      assert {:snooze, 30} = perform_job(Workers.BackfillLinks, %{release_id: release.id})
      refute Releases.doc_links(release.id)
      release(holder)
    end

    test "first upload waits for the publisher to commit has_docs", %{
      package: package,
      release: release,
      key: key
    } do
      release = Ecto.Changeset.change(release, has_docs: false) |> Repo.update!()
      holder = hold_lock(:staged_publish, {package.repository_id, package.name})

      assert {:snooze, 30} = perform_job(Workers.Upload, %{key: key})
      refute Hexpm.Store.get(:docs_bucket, "#{package.name}/1.0.0/index.html")
      refute Releases.doc_links(release.id)

      Ecto.Changeset.change(release, has_docs: true) |> Repo.update!()
      release(holder)
      assert :ok = perform_job(Workers.Upload, %{key: key})
      assert Releases.doc_links(release.id)["pages"] == ["index.html"]
    end

    test "upload snoozes while another job holds the package", %{package: package, key: key} do
      holder = hold_package(package.name)

      assert {:snooze, 30} = perform_job(Workers.Upload, %{key: key})
      refute Hexpm.Store.get(:docs_bucket, "#{package.name}/1.0.0/index.html")
      assert all_enqueued(worker: Hexpm.CDN.PurgeWorker) == []

      release(holder)
      assert :ok = perform_job(Workers.Upload, %{key: key})
      assert Hexpm.Store.get(:docs_bucket, "#{package.name}/1.0.0/index.html") =~ "1.0.0"
    end

    test "delete snoozes while another job holds the package", %{
      package: package,
      release: release,
      key: key
    } do
      Hexpm.Store.put(:docs_bucket, "#{package.name}/1.0.0/index.html", "1.0.0")
      Ecto.Changeset.change(release, has_docs: false) |> Repo.update!()
      holder = hold_package(package.name)

      assert {:snooze, 30} = perform_job(Workers.Delete, %{key: key})
      assert Hexpm.Store.get(:docs_bucket, "#{package.name}/1.0.0/index.html") == "1.0.0"

      release(holder)
      assert :ok = perform_job(Workers.Delete, %{key: key})
      refute Hexpm.Store.get(:docs_bucket, "#{package.name}/1.0.0/index.html")
    end

    test "sitemap snoozes while another job holds the package", %{package: package, key: key} do
      holder = hold_package(package.name)

      assert {:snooze, 30} = perform_job(Workers.Sitemap, %{key: key})
      refute Hexpm.Store.get(:docs_bucket, "#{package.name}/sitemap.xml")

      release(holder)
      assert :ok = perform_job(Workers.Sitemap, %{key: key})
      assert Hexpm.Store.get(:docs_bucket, "#{package.name}/sitemap.xml")
    end

    test "upload runs beside a job holding another package", %{package: package, key: key} do
      holder = hold_package("other_locked_docs")

      assert :ok = perform_job(Workers.Upload, %{key: key})
      assert Hexpm.Store.get(:docs_bucket, "#{package.name}/1.0.0/index.html") =~ "1.0.0"

      release(holder)
    end
  end

  defp guide_page(package, source) do
    """
    <html><head></head><body>
    <footer class="footer"><a href="https://preview.hex.pm/preview/#{package.name}/1.0.0/show/#{source}">current file</a></footer>
    </body></html>
    """
  end

  # Holds the package's lock on its own connection until released. A session
  # lock, so it is free by the time the holder replies.
  defp hold_package(package), do: hold_lock(:hexdocs, {"hexpm", package})

  defp hold_lock(lock, key) do
    parent = self()
    params = [Hexpm.RepoBase.advisory_lock_key(lock), :erlang.phash2(key)]

    holder =
      spawn_link(fn ->
        :ok = Ecto.Adapters.SQL.Sandbox.checkout(Hexpm.RepoBase)
        Hexpm.RepoBase.query!("SELECT pg_advisory_lock($1, $2)", params)
        send(parent, :locked)

        receive do
          :release ->
            Hexpm.RepoBase.query!("SELECT pg_advisory_unlock($1, $2)", params)
            send(parent, :released)
        end
      end)

    assert_receive :locked
    holder
  end

  defp release(holder) do
    send(holder, :release)
    assert_receive :released
  end

  defp use_replacing_store(key, replacement) do
    original = Application.fetch_env!(:hexpm, :repo_bucket)
    Application.put_env(:hexpm, :repo_bucket, {ReplacingStore, "repo_bucket"})
    ReplacingStore.replace_after_read(key, replacement)

    on_exit(fn ->
      ReplacingStore.clear()
      Application.put_env(:hexpm, :repo_bucket, original)
    end)
  end

  defp use_search_mock(fun) do
    previous = Application.fetch_env!(:hexpm, :hexdocs_search_impl)
    Application.put_env(:hexpm, :hexdocs_search_impl, Hexpm.Hexdocs.Search.Mock)

    try do
      fun.()
    after
      Application.put_env(:hexpm, :hexdocs_search_impl, previous)
    end
  end
end
