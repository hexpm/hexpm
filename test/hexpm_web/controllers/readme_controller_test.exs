defmodule HexpmWeb.ReadmeControllerTest do
  use HexpmWeb.ConnCase, async: true
  use Oban.Testing, repo: Hexpm.RepoBase

  alias Hexpm.Repository.Releases
  alias Hexpm.Hexdocs.Workers.BackfillLinks

  setup do
    package = insert(:package, name: "my_package")

    insert(
      :release,
      package: package,
      version: "1.0.0",
      meta: build(:release_metadata, app: package.name)
    )

    %{package: package}
  end

  defp mock_file_list_and_readme(package_name, version, filename, content) do
    Hexpm.Store.put(
      :preview_bucket,
      "file_lists/#{package_name}-#{version}.json",
      JSON.encode!([filename])
    )

    Hexpm.Store.put(:preview_bucket, "files/#{package_name}/#{version}/#{filename}", content)
  end

  defp mock_file_list(package_name, version, files) do
    Hexpm.Store.put(
      :preview_bucket,
      "file_lists/#{package_name}-#{version}.json",
      JSON.encode!(files)
    )
  end

  defp readme_get_from(ip, path) do
    build_conn()
    |> Map.put(:host, "readme.localhost")
    |> Map.put(:remote_ip, ip)
    |> get(path)
  end

  defp readme_get(path) do
    build_conn()
    |> Map.put(:host, "readme.localhost")
    |> get(path)
  end

  test "a missing index queues one job and the same release uses it on the next request", %{
    package: package
  } do
    release =
      Releases.get(package, "1.0.0") |> Ecto.Changeset.change(has_docs: true) |> Repo.update!()

    mock_file_list_and_readme(package.name, "1.0.0", "README.md", "[Registry](REGISTRY.md)")
    mock_file_list(package.name, "1.0.0", ["README.md", "REGISTRY.md"])
    path = "/#{package.name}/1.0.0"

    for _ <- 1..2 do
      assert html_response(readme_get(path), 200) =~ "/preview/my_package/1.0.0/REGISTRY.md"
    end

    assert [_] = all_enqueued(worker: BackfillLinks, args: %{release_id: release.id})

    pages =
      for {page, file} <- [{"readme.html", "README.md"}, {"registry.html", "REGISTRY.md"}] do
        html =
          ~s(<div id="top-content"><div class="top-heading"><a title="View Source" href="https://github.com/acme/demo/blob/v1/#{file}#L1">Source</a></div></div>)

        {page, html}
      end

    Hexpm.Store.put(:repo_bucket, "docs/#{package.name}-1.0.0.tar.gz", create_docs_tar(pages))

    for {page, html} <- pages do
      Hexpm.Store.put(:docs_bucket, "#{package.name}/1.0.0/#{page}", html)
    end

    assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :heavy)

    assert html_response(readme_get(path), 200) =~
             "http://my-package.localhost:5002/1.0.0/registry.html"
  end

  test "requests don't restart a discarded backfill, but an operator scan can", %{
    package: package
  } do
    release = insert(:release, package: package, version: "2.0.0", has_docs: true)
    Releases.put_doc_files("hexpm", package.name, "2.0.0", ["README.md"])
    mock_file_list_and_readme(package.name, "2.0.0", "README.md", "[Example](guide.html)")
    path = "/#{package.name}/2.0.0"
    args = %{release_id: release.id}

    assert html_response(readme_get(path), 200) =~ "Example"
    assert [job] = all_enqueued(worker: BackfillLinks, args: args)

    assert_raise RuntimeError, ~r/Hexdocs archive not found/, fn ->
      perform_job(BackfillLinks, args)
    end

    job
    |> Ecto.Changeset.change(state: "discarded", discarded_at: DateTime.utc_now())
    |> Repo.update!()

    assert html_response(readme_get(path), 200) =~ "Example"
    refute_enqueued(worker: BackfillLinks, args: args)

    assert {:ok, %{enqueued: 1}} = Hexpm.AdminTasks.backfill_doc_links()
    assert_enqueued(worker: BackfillLinks, args: args)
  end

  test "requests don't repeat a cancelled backfill for missing published docs", %{
    package: package
  } do
    release = insert(:release, package: package, version: "2.0.0", has_docs: true)
    mock_file_list_and_readme(package.name, "2.0.0", "README.md", "[Guide](guide.html)")
    path = "/#{package.name}/2.0.0"
    args = %{release_id: release.id}
    tar = create_docs_tar([{"guide.html", "page"}])
    Hexpm.Store.put(:repo_bucket, "docs/#{package.name}-2.0.0.tar.gz", tar)

    assert html_response(readme_get(path), 200) =~ "Guide"
    assert_enqueued(worker: BackfillLinks, args: args)
    assert %{cancelled: 1, failure: 0} = Oban.drain_queue(queue: :heavy)

    refute html_response(readme_get(path), 200) =~ "guide.html"
    refute_enqueued(worker: BackfillLinks, args: args)
    refute Releases.doc_links(release.id)
  end

  test "plain text and releases without docs skip the index", %{package: package} do
    insert(:release, package: package, version: "2.0.0", has_docs: true)

    for {version, filename} <- [{"1.0.0", "README.md"}, {"2.0.0", "README.txt"}] do
      mock_file_list_and_readme(package.name, version, filename, "Hello")

      queries =
        capture_queries(fn ->
          assert html_response(readme_get("/#{package.name}/#{version}"), 200) =~ "Hello"
        end)

      refute Enum.any?(queries, &(&1 =~ "release_doc_links"))
      refute_enqueued(worker: BackfillLinks)
    end
  end

  test "Markdown without relative paths skips the index and backfill", %{package: package} do
    insert(:release, package: package, version: "2.0.0", has_docs: true)

    content = """
    # Example

    [Local](#example) [External](https://hex.pm) ![Logo](//example.com/logo.png)
    <script src="ignored.js"></script>
    """

    mock_file_list_and_readme(package.name, "2.0.0", "README.md", content)

    queries =
      capture_queries(fn ->
        html = html_response(readme_get("/#{package.name}/2.0.0"), 200)
        assert html =~ "#user-content-example"
        assert html =~ "https://hex.pm"
        assert html =~ "/img/fetch/"
      end)

    refute Enum.any?(queries, &(&1 =~ "release_doc_links"))
    refute_enqueued(worker: BackfillLinks)
  end

  test "the selected release's index is loaded once regardless of link count", %{package: package} do
    release = insert(:release, package: package, version: "2.0.0", has_docs: true)
    Releases.insert_doc_links(release.id, <<0::256>>, %{"pages" => ["guide.html"]})

    for count <- [1, 100] do
      content = String.duplicate("[Guide](guide.html) ", count)
      mock_file_list_and_readme(package.name, "2.0.0", "README.md", content)
      session = :trace.session_create(:readme_storage, self(), [])
      reads = [{{Hexpm.Store, :get, 3}, 2}, {{Hexpm.Store, :size, 2}, 1}]

      try do
        1 = :trace.process(session, self(), true, [:call])
        for {call, _} <- reads, do: 1 = :trace.function(session, call, true, [:call_time])

        queries =
          capture_queries(fn ->
            html = html_response(readme_get("/#{package.name}/2.0.0"), 200)

            assert Enum.count(LazyHTML.query(LazyHTML.from_document(html), "article a")) == count
            assert html =~ "http://my-package.localhost:5002/2.0.0/guide.html"
          end)

        assert Enum.count(queries, &(&1 =~ ~s(FROM "release_doc_links"))) == 1

        for {call, expected} <- reads do
          assert {:call_time, [{_, ^expected, _, _}]} = :trace.info(session, call, :call_time)
        end
      after
        :trace.session_destroy(session)
      end
    end

    refute_enqueued(worker: BackfillLinks)
  end

  describe "show/2 for private packages" do
    setup do
      repository = insert(:repository)

      package =
        insert(:package,
          repository_id: repository.id,
          name: "private_readme",
          meta: build(:package_metadata, links: %{"GitHub" => "https://github.com/acme/demo"})
        )

      insert(
        :release,
        package: package,
        version: "1.0.0",
        meta: build(:release_metadata, app: package.name)
      )

      Hexpm.Store.put(
        :preview_bucket,
        "repos/#{repository.name}/file_lists/#{package.name}-1.0.0.json",
        JSON.encode!(["README.md"])
      )

      Hexpm.Store.put(
        :preview_bucket,
        "repos/#{repository.name}/files/#{package.name}/1.0.0/README.md",
        "# Private Package"
      )

      %{repository: repository, private_package: package}
    end

    test "links stay within the private release without exposing the iframe token", %{
      repository: repo,
      private_package: package
    } do
      meta =
        build(:release_metadata,
          source_url_pattern: "https://github.com/acme/demo/blob/HEAD/%{path}"
        )

      release = insert(:release, package: package, version: "2.0.0", meta: meta, has_docs: true)

      Releases.insert_doc_links(release.id, <<0::256>>, %{
        "pages" => ["guide.html"],
        "pattern" => "https://github.com/acme/demo/blob/v2/%{path}"
      })

      prefix = "repos/#{repo.name}"

      Hexpm.Store.put(
        :preview_bucket,
        "#{prefix}/file_lists/#{package.name}-2.0.0.json",
        JSON.encode!(~w(README.md CHANGELOG.md mix.exs))
      )

      Hexpm.Store.put(
        :preview_bucket,
        "#{prefix}/files/#{package.name}/2.0.0/README.md",
        "[Notes](CHANGELOG.md) [Code](mix.exs) [Guide](guide.html#setup) [Secret](absent.md) ![Hidden](absent.png)"
      )

      token = HexpmWeb.ReadmeToken.sign(repo.name, package.name, "2.0.0")

      html =
        readme_get("/#{repo.name}/#{package.name}/2.0.0?token=#{token}") |> html_response(200)

      assert html =~ "/packages/#{repo.name}/#{package.name}/2.0.0/changelog"
      assert html =~ "/packages/#{repo.name}/#{package.name}/2.0.0/raw/mix.exs"

      assert html =~
               "http://#{Hexpm.Utils.name_to_subdomain(repo.name)}.localhost:5002/#{package.name}/2.0.0/guide.html#setup"

      refute html =~ token
      refute html =~ "github.com"
      refute html =~ "/img/fetch/"
      refute html =~ "absent.md"
    end

    test "the signed proxy can load a packaged image with an existing query", %{
      repository: repo,
      private_package: package
    } do
      prefix = "repos/#{repo.name}"
      root = "#{package.name}/1.0.0"

      Hexpm.Store.put(
        :preview_bucket,
        "#{prefix}/file_lists/#{package.name}-1.0.0.json",
        JSON.encode!(~w(README.md docs/logo.png))
      )

      Hexpm.Store.put(:preview_bucket, "#{prefix}/files/#{root}/docs/logo.png", "logo")

      Hexpm.Store.put(
        :preview_bucket,
        "#{prefix}/files/#{root}/README.md",
        "![Logo](docs/logo.png?v=2&token=abc#gh-light-mode-only)"
      )

      token = HexpmWeb.ReadmeToken.sign(repo.name, package.name, "1.0.0")
      html = readme_get("/#{repo.name}/#{root}?token=#{token}") |> html_response(200)

      [proxy] =
        html
        |> LazyHTML.from_document()
        |> LazyHTML.query("img.color-scheme-light")
        |> LazyHTML.attribute("src")

      url = proxy |> String.split("/") |> List.last() |> Base.decode16!(case: :lower)
      assert proxy == HexpmWeb.Readme.URLRewriter.proxy_image_url(url)

      assert String.starts_with?(
               url,
               "https://localhost:5000/packages/#{repo.name}/#{root}/readme-image/docs/logo.png?"
             )

      uri = URI.parse(url)
      assert URI.decode_query(uri.query)["v"] == "2"
      assert is_nil(uri.fragment)
      assert build_conn() |> get(uri.path <> "?" <> uri.query) |> response(200) == "logo"
    end

    test "renders README with a valid token", %{
      repository: repository,
      private_package: package
    } do
      token = HexpmWeb.ReadmeToken.sign(repository.name, package.name, "1.0.0")

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{repository.name}/#{package.name}/1.0.0?token=#{token}")

      assert conn.status == 200
      assert conn.resp_body =~ "Private Package"
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    end

    test "shows no README for missing, mismatched, or expired tokens", %{
      repository: repository,
      private_package: package
    } do
      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{repository.name}/#{package.name}/1.0.0")

      assert conn.status == 404

      other_token = HexpmWeb.ReadmeToken.sign(repository.name, "other_package", "1.0.0")

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{repository.name}/#{package.name}/1.0.0?token=#{other_token}")

      assert conn.status == 200
      assert conn.resp_body =~ "readme-not-found"
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]

      version_token = HexpmWeb.ReadmeToken.sign(repository.name, package.name, "2.0.0")

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{repository.name}/#{package.name}/1.0.0?token=#{version_token}")

      assert conn.resp_body =~ "readme-not-found"
    end
  end

  describe "show/2" do
    test "renders README for package with version", %{package: package} do
      mock_file_list_and_readme(
        package.name,
        "1.0.0",
        "README.md",
        "# My Package\n\nThis is a test README."
      )

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{package.name}/1.0.0")

      assert conn.status == 200
      assert conn.resp_body =~ "My Package"
      assert conn.resp_body =~ "This is a test README."
      assert get_resp_header(conn, "content-security-policy") |> List.first() =~ "frame-ancestors"
      assert get_resp_header(conn, "cache-control") == ["public, max-age=86400"]
    end

    test "redirects versionless URL to latest version", %{package: package} do
      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{package.name}")

      assert conn.status == 302
      assert get_resp_header(conn, "location") == ["/#{package.name}/1.0.0"]
      assert get_resp_header(conn, "cache-control") == ["public, max-age=3600"]
    end

    test "renders plain text for non-markdown README", %{package: package} do
      mock_file_list_and_readme(
        package.name,
        "1.0.0",
        "README",
        "Plain text README content"
      )

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{package.name}/1.0.0")

      assert conn.status == 200
      assert conn.resp_body =~ ~s(<pre class="plain-text">)
      assert conn.resp_body =~ "Plain text README content"
    end

    test "shows a message instead of a README over 1 MB", %{package: package} do
      mock_file_list_and_readme(
        package.name,
        "1.0.0",
        "README.md",
        String.duplicate("x", 1_500_000)
      )

      conn = readme_get("/#{package.name}/1.0.0")

      assert conn.status == 200
      assert conn.resp_body =~ "<p>README.md is too large to be displayed (1.5 MB).</p>"
      refute conn.resp_body =~ "xxxx"
      assert get_resp_header(conn, "cache-control") == ["public, max-age=86400"]
    end

    test "renders plain text for .txt README", %{package: package} do
      mock_file_list_and_readme(package.name, "1.0.0", "README.txt", "Text README")

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{package.name}/1.0.0")

      assert conn.status == 200
      assert conn.resp_body =~ ~s(<pre class="plain-text">)
      assert conn.resp_body =~ "Text README"
    end

    test "shows no README when file list has no readme files", %{package: package} do
      mock_file_list(package.name, "1.0.0", ["lib/my_package.ex", "mix.exs"])

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{package.name}/1.0.0")

      assert conn.status == 200
      assert conn.resp_body =~ "readme-not-found"
    end

    test "shows no README when no file list exists", %{package: package} do
      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{package.name}/1.0.0")

      assert conn.status == 200
      assert conn.resp_body =~ "readme-not-found"
    end

    test "shows no README for nonexistent package" do
      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/nonexistent_package/1.0.0")

      assert conn.status == 200
      assert conn.resp_body =~ "readme-not-found"

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/nonexistent_package")

      assert conn.status == 200
      assert conn.resp_body =~ "readme-not-found"
    end

    test "shows no README for nonexistent version", %{package: package} do
      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{package.name}/99.99.99")

      assert conn.status == 200
      assert conn.resp_body =~ "readme-not-found"
    end

    test "returns 404 for non-readme paths on readme host" do
      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/dashboard/security/change-password")

      assert conn.status == 404
    end

    test "returns 404 for root path on readme host" do
      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/")

      assert conn.status == 404
    end

    test "sanitizes HTML in README", %{package: package} do
      mock_file_list_and_readme(
        package.name,
        "1.0.0",
        "README.md",
        "# Title\n\n<script>alert(1)</script>\n\nSafe content."
      )

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{package.name}/1.0.0")

      assert conn.status == 200
      refute conn.resp_body =~ "<script>alert"
      assert conn.resp_body =~ "Safe content."
    end

    test "sets correct CSP headers", %{package: package} do
      mock_file_list_and_readme(package.name, "1.0.0", "README.md", "# Test")

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{package.name}/1.0.0")

      [csp] = get_resp_header(conn, "content-security-policy")
      assert csp =~ "default-src 'none'"
      assert csp =~ "script-src 'nonce-"
      assert csp =~ "style-src 'nonce-"
      assert csp =~ "img-src"
      assert csp =~ "frame-ancestors"
    end

    test "syntax highlights elixir code blocks", %{package: package} do
      mock_file_list_and_readme(
        package.name,
        "1.0.0",
        "README.md",
        "```elixir\nIO.puts(\"hello\")\n```"
      )

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{package.name}/1.0.0")

      assert conn.status == 200
      # Code Highlighter wraps tokens in spans with class attributes
      assert conn.resp_body =~ "<span class=\""
      # The code content should be present
      assert conn.resp_body =~ "IO"
      assert conn.resp_body =~ "puts"
    end

    test "decodes single quotes in highlighted code blocks", %{package: package} do
      mock_file_list_and_readme(
        package.name,
        "1.0.0",
        "README.md",
        "```erlang\n{'div', []}.\n```"
      )

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{package.name}/1.0.0")

      assert conn.status == 200
      assert conn.resp_body =~ ~s|class="l-constant">&#39;div&#39;|
    end

    test "preserves newlines in unhighlighted code blocks", %{package: package} do
      mock_file_list_and_readme(
        package.name,
        "1.0.0",
        "README.md",
        "```\nfoo\nbar\nbaz\n```"
      )

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{package.name}/1.0.0")

      assert conn.status == 200
      # The lines must stay on separate lines; a collapsed block would not
      # match the newline-separated pattern.
      assert conn.resp_body =~ ~r/foo.*\n.*bar.*\n.*baz/
    end

    test "preserves newlines in highlighted code blocks", %{package: package} do
      mock_file_list_and_readme(
        package.name,
        "1.0.0",
        "README.md",
        "```elixir\nfoo\nbar\nbaz\n```"
      )

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{package.name}/1.0.0")

      assert conn.status == 200
      # The lines must stay on separate lines even when wrapped in
      # highlighting markup; a collapsed block would not match.
      assert conn.resp_body =~ ~r/foo.*\n.*bar.*\n.*baz/
    end

    test "consumes inline attribute list markers after tables", %{package: package} do
      mock_file_list_and_readme(
        package.name,
        "1.0.0",
        "README.md",
        "| a | b |\n|---|---|\n| 1 | 2 |\n{: .my-class}\n"
      )

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{package.name}/1.0.0")

      assert conn.status == 200
      assert conn.resp_body =~ "<table"
      # The marker is stripped, not rendered as a literal table row.
      refute conn.resp_body =~ "{:"
    end

    test "renders task list checkboxes", %{package: package} do
      mock_file_list_and_readme(
        package.name,
        "1.0.0",
        "README.md",
        "- [ ] unchecked\n- [x] checked\n- normal\n"
      )

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{package.name}/1.0.0")

      assert conn.status == 200
      assert conn.resp_body =~ ~s[<input type="checkbox" disabled=""/>]
      assert conn.resp_body =~ ~s[<input type="checkbox" checked="" disabled=""/>]
      assert conn.resp_body =~ "unchecked"
      assert conn.resp_body =~ "checked"
      assert conn.resp_body =~ "normal"
    end

    test "renders markdown with parse warnings", %{package: package} do
      mock_file_list_and_readme(
        package.name,
        "1.0.0",
        "README.md",
        "# Title\n\nSome `unclosed backtick"
      )

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{package.name}/1.0.0")

      assert conn.status == 200
      assert conn.resp_body =~ "Title"
    end

    test "rewrites image URLs to proxy", %{package: package} do
      mock_file_list_and_readme(
        package.name,
        "1.0.0",
        "README.md",
        "![logo](https://example.com/logo.png)"
      )

      conn =
        build_conn()
        |> Map.put(:host, "readme.localhost")
        |> get("/#{package.name}/1.0.0")

      assert conn.status == 200
      assert conn.resp_body =~ "http://localhost:5000/img/fetch/"
      refute conn.resp_body =~ ~s[src="https://example.com/logo.png"]
    end
  end

  describe "rate limit" do
    test "throttles requests per address", %{package: package} do
      mock_file_list_and_readme(package.name, "1.0.0", "README.md", "# My Package")
      align_to_throttle_bucket()
      ip = {10, 20, 30, 40}

      conn = readme_get_from(ip, "/#{package.name}/1.0.0")
      assert conn.status == 200
      assert get_resp_header(conn, "x-ratelimit-limit") == ["100"]
      assert get_resp_header(conn, "x-ratelimit-remaining") == ["99"]

      time = System.system_time(:millisecond)

      for _ <- 1..99 do
        assert {:allow, _data} = HexpmWeb.Plugs.Attack.readme_ip_throttle(ip, time: time)
      end

      conn = readme_get_from(ip, "/#{package.name}/1.0.0")
      assert conn.status == 429
      assert get_resp_header(conn, "x-ratelimit-limit") == ["100"]
      assert get_resp_header(conn, "x-ratelimit-remaining") == ["0"]
      assert [_] = get_resp_header(conn, "retry-after")
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
      assert get_resp_header(conn, "content-security-policy") |> List.first() =~ "frame-ancestors"
      assert conn.resp_body =~ "readme-not-found"
      assert conn.resp_body =~ ~r/<script nonce="[^"]+">/
      refute conn.resp_body =~ "API"
      refute conn.resp_body =~ "My Package"

      conn = readme_get_from({10, 20, 30, 41}, "/#{package.name}/1.0.0")
      assert conn.status == 200
    end
  end

  describe "show/2 with a kind" do
    test "renders a recognized doc kind", %{package: package} do
      mock_file_list_and_readme(
        package.name,
        "1.0.0",
        "CHANGELOG.md",
        "# Changelog\n\nv1.0.0 notes"
      )

      conn = readme_get("/#{package.name}/1.0.0?kind=changelog")

      assert conn.status == 200
      assert conn.resp_body =~ "Changelog"
      assert conn.resp_body =~ "v1.0.0 notes"
      assert get_resp_header(conn, "cache-control") == ["public, max-age=86400"]
    end

    test "renders the not-found page when the requested kind is missing", %{package: package} do
      mock_file_list(package.name, "1.0.0", ["README.md"])

      conn = readme_get("/#{package.name}/1.0.0?kind=changelog")

      assert conn.status == 200
      assert conn.resp_body =~ "readme-not-found"
    end

    test "404s for an unrecognized kind", %{package: package} do
      conn = readme_get("/#{package.name}/1.0.0?kind=bogus")

      assert conn.status == 404
    end

    test "preserves the kind through the versionless redirect", %{package: package} do
      conn = readme_get("/#{package.name}?kind=changelog")

      assert conn.status == 302
      assert get_resp_header(conn, "location") == ["/#{package.name}/1.0.0?kind=changelog"]
      assert get_resp_header(conn, "cache-control") == ["public, max-age=3600"]
    end

    test "no kind param behaves exactly like :readme (back-compat)", %{package: package} do
      mock_file_list_and_readme(package.name, "1.0.0", "README.md", "# Hi")

      conn = readme_get("/#{package.name}/1.0.0")

      assert conn.status == 200
      assert conn.resp_body =~ "Hi"
    end
  end

  describe "show/2 for private packages with a kind" do
    setup do
      repository = insert(:repository)
      package = insert(:package, repository_id: repository.id, name: "private_docs")

      insert(
        :release,
        package: package,
        version: "1.0.0",
        meta: build(:release_metadata, app: package.name)
      )

      Hexpm.Store.put(
        :preview_bucket,
        "repos/#{repository.name}/file_lists/#{package.name}-1.0.0.json",
        JSON.encode!(["README.md", "SECURITY.md"])
      )

      Hexpm.Store.put(
        :preview_bucket,
        "repos/#{repository.name}/files/#{package.name}/1.0.0/SECURITY.md",
        "# Report a vulnerability"
      )

      %{repository: repository, private_package: package}
    end

    test "renders a recognized kind with a valid token", %{
      repository: repository,
      private_package: package
    } do
      token = HexpmWeb.ReadmeToken.sign(repository.name, package.name, "1.0.0")

      conn = readme_get("/#{repository.name}/#{package.name}/1.0.0?token=#{token}&kind=security")

      assert conn.status == 200
      assert conn.resp_body =~ "Report a vulnerability"
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    end

    test "404s for an unrecognized kind even with a valid token", %{
      repository: repository,
      private_package: package
    } do
      token = HexpmWeb.ReadmeToken.sign(repository.name, package.name, "1.0.0")

      conn = readme_get("/#{repository.name}/#{package.name}/1.0.0?token=#{token}&kind=bogus")

      assert conn.status == 404
    end

    test "repository-scoped URL with no token at all 404s regardless of kind", %{
      repository: repository,
      private_package: package
    } do
      conn = readme_get("/#{repository.name}/#{package.name}/1.0.0?kind=security")

      assert conn.status == 404
    end
  end
end
