defmodule HexpmWeb.API.DocsControllerTest do
  use HexpmWeb.ConnCase

  import Ecto.Query, only: [from: 2]
  alias Hexpm.Accounts.AuditLog
  alias Hexpm.Repository.{Package, Repository}

  # Staged publishing follows the Workload Identity flag, and these tests publish directly.
  setup do
    put_feature_flag(:workload_identity, mode: :off)
  end

  setup do
    user = insert(:user)
    {:ok, user: user}
  end

  describe "GET /api/packages/:name/releases/:version/docs" do
    test "return 404 on no docs" do
      package = insert(:package)
      insert(:release, package: package, version: "0.0.1", has_docs: false)

      build_conn()
      |> get("/api/packages/#{package.name}/releases/0.0.1/docs")
      |> response(404)
    end

    test "redirects to tarball" do
      package = insert(:package)
      insert(:release, package: package, version: "0.0.1", has_docs: true)

      conn = get(build_conn(), "/api/packages/#{package.name}/releases/0.0.1/docs")
      assert redirected_to(conn) =~ "/docs/#{package.name}-0.0.1.tar.gz"
    end
  end

  describe "GET /api/repos/:repo/packages/:name/releases/:version/docs" do
    test "authorizes", %{user: user} do
      repository = insert(:repository)
      package = insert(:package, repository_id: repository.id)
      insert(:release, package: package, version: "0.0.1", has_docs: true)

      build_conn()
      |> get("/api/repos/#{repository.name}/packages/#{package.name}/releases/0.0.1/docs")
      |> response(404)

      build_conn()
      |> put_req_header("authorization", key_for(user))
      |> get("/api/repos/#{repository.name}/packages/#{package.name}/releases/0.0.1/docs")
      |> response(404)
    end

    test "redirects to tarball", %{user: user} do
      repository = insert(:repository)
      package = insert(:package, repository_id: repository.id)
      insert(:release, package: package, version: "0.0.1", has_docs: true)
      insert(:organization_user, organization: repository.organization, user: user)

      conn =
        build_conn()
        |> put_req_header("authorization", key_for(user))
        |> get("/api/repos/#{repository.name}/packages/#{package.name}/releases/0.0.1/docs")

      assert redirected_to(conn) =~ "/repos/#{repository.name}/docs/#{package.name}-0.0.1.tar.gz"
    end
  end

  describe "POST /api/packages/:name/releases/:version/docs" do
    test "release docs", %{user: user} do
      package = insert(:package, package_owners: [build(:package_owner, user: user)])
      insert(:release, package: package, version: "0.0.1")

      publish_docs(user, package, "0.0.1", [{~c"index.html", "package v0.0.1"}])
      |> response(201)

      assert Hexpm.Repo.get_by!(assoc(package, :releases), version: "0.0.1").has_docs
      assert Hexpm.Store.get(:repo_bucket, "docs/#{package.name}-0.0.1.tar.gz", [])

      log = Hexpm.Repo.one!(AuditLog)
      assert log.user_id == user.id
      assert log.action == "docs.publish"
      assert log.params["package"]["name"] == package.name
      assert log.params["release"]["version"] == "0.0.1"
    end

    test "validates size", %{user: user} do
      package = insert(:package, package_owners: [build(:package_owner, user: user)])
      insert(:release, package: package, version: "0.0.1")
      body = <<0::unquote(8 * (16 * 1024 * 1024 + 1))>>

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/packages/#{package.name}/releases/0.0.1/docs", body)

      assert json_response(conn, 422)["errors"] == %{"tar" => "too big"}
    end

    test "validates uncompressed size", %{user: user} do
      package = insert(:package, package_owners: [build(:package_owner, user: user)])
      insert(:release, package: package, version: "0.0.1")

      # Create a gzip that decompresses to more than 128MB
      # Zeros compress extremely well
      body = :zlib.gzip(:binary.copy(<<0>>, 128 * 1024 * 1024 + 1))

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/packages/#{package.name}/releases/0.0.1/docs", body)

      assert json_response(conn, 422)["errors"] == %{"tar" => "too big (uncompressed)"}
    end

    test "rejects a body that isn't valid gzip", %{user: user} do
      package = insert(:package, package_owners: [build(:package_owner, user: user)])
      insert(:release, package: package, version: "0.0.1")

      tar = [
        Hexpm.TarballHelpers.tar_entry("index.html", ?0, "docs"),
        Hexpm.TarballHelpers.tar_end()
      ]

      gzip = :zlib.gzip(tar)
      wrong_checksum = binary_part(gzip, 0, byte_size(gzip) - 8) <> <<0::64>>

      for body <- [IO.iodata_to_binary(tar), wrong_checksum] do
        conn =
          build_conn()
          |> put_req_header("content-type", "application/octet-stream")
          |> put_req_header("authorization", key_for(user))
          |> post("/api/packages/#{package.name}/releases/0.0.1/docs", body)

        assert json_response(conn, 422)["errors"] == %{
                 "tar" => "invalid tarball: bad gzip compression"
               }
      end

      refute Hexpm.Repo.get_by!(assoc(package, :releases), version: "0.0.1").has_docs
    end

    test "validates the number of files", %{user: user} do
      package = insert(:package, package_owners: [build(:package_owner, user: user)])
      insert(:release, package: package, version: "0.0.1")
      files = for i <- 1..10_001, do: {~c"file#{i}.html", ""}

      conn = publish_docs(user, package, "0.0.1", files)

      assert json_response(conn, 422)["errors"] == %{"tar" => "tarball has more than 10000 files"}
      refute Hexpm.Repo.get_by!(assoc(package, :releases), version: "0.0.1").has_docs
    end

    test "rejects symlinks", %{user: user} do
      package = insert(:package, package_owners: [build(:package_owner, user: user)])
      insert(:release, package: package, version: "0.0.1")

      body =
        :zlib.gzip([
          Hexpm.TarballHelpers.tar_entry("index.html", ?0, "docs"),
          Hexpm.TarballHelpers.tar_entry("link", ?2),
          Hexpm.TarballHelpers.tar_end()
        ])

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/packages/#{package.name}/releases/0.0.1/docs", body)

      assert json_response(conn, 422)["errors"] == %{
               "tar" => "unsupported file type in tarball: link (symlink)"
             }

      refute Hexpm.Repo.get_by!(assoc(package, :releases), version: "0.0.1").has_docs
    end

    test "rejects a file that repeats a read-only file", %{user: user} do
      package = insert(:package, package_owners: [build(:package_owner, user: user)])
      insert(:release, package: package, version: "0.0.1")

      body =
        :zlib.gzip([
          Hexpm.TarballHelpers.tar_entry("index.html", ?0, "docs", 0),
          Hexpm.TarballHelpers.tar_entry("#", ?0, "first", 0),
          Hexpm.TarballHelpers.tar_entry("#", ?0, "second", 0),
          Hexpm.TarballHelpers.tar_end()
        ])

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/packages/#{package.name}/releases/0.0.1/docs", body)

      assert json_response(conn, 422)["errors"] == %{
               "tar" => "duplicate of a read-only file in tarball: #"
             }

      refute Hexpm.Repo.get_by!(assoc(package, :releases), version: "0.0.1").has_docs
    end

    test "refuses an unauthorized caller before reading the body" do
      package = insert(:package, package_owners: [build(:package_owner, user: insert(:user))])
      insert(:release, package: package, version: "0.0.1")

      conn = publish_docs(insert(:user), package, "0.0.1", [{~c"index.html", "package v0.0.1"}])

      assert json_response(conn, 403)
      refute Map.has_key?(conn.params, "body")
      refute Hexpm.Repo.get_by!(assoc(package, :releases), version: "0.0.1").has_docs
    end
  end

  describe "POST /api/repos/:repository/packages/:name/releases/:version/docs" do
    test "release docs authorizes user", %{user: user} do
      repository = insert(:repository)

      package =
        insert(
          :package,
          repository_id: repository.id,
          package_owners: [build(:package_owner, user: user)]
        )

      insert(:release, package: package, version: "0.0.1")

      publish_docs(user, repository, package, "0.0.1", [{~c"index.html", "package v0.0.1"}])
      |> response(404)

      refute Hexpm.Repo.get_by!(assoc(package, :releases), version: "0.0.1").has_docs
    end

    test "release docs authorizes organization" do
      repository = insert(:repository)
      organization = repository.organization
      other_organization = insert(:organization)

      package =
        insert(
          :package,
          repository_id: repository.id
        )

      insert(:release, package: package, version: "0.0.1")

      publish_docs(
        other_organization,
        repository,
        package,
        "0.0.1",
        [{~c"index.html", "package v0.0.1"}]
      )
      |> response(404)

      refute Hexpm.Repo.get_by!(assoc(package, :releases), version: "0.0.1").has_docs

      publish_docs(organization, repository, package, "0.0.1", [
        {~c"index.html", "package v0.0.1"}
      ])
      |> response(201)

      assert Hexpm.Repo.get_by!(assoc(package, :releases), version: "0.0.1").has_docs
    end

    test "release docs", %{user: user} do
      repository = insert(:repository)

      package =
        insert(
          :package,
          repository_id: repository.id,
          package_owners: [build(:package_owner, user: user)]
        )

      insert(:release, package: package, version: "0.0.1")
      insert(:organization_user, organization: repository.organization, user: user)

      conn =
        publish_docs(user, repository, package, "0.0.1", [{~c"index.html", "package v0.0.1"}])

      assert response(conn, 201)
      assert get_resp_header(conn, "cache-control") == ["private, max-age=60"]

      assert Hexpm.Repo.get_by!(assoc(package, :releases), version: "0.0.1").has_docs

      tar_key = "repos/#{repository.name}/docs/#{package.name}-0.0.1.tar.gz"
      assert Hexpm.Store.get(:repo_bucket, tar_key, [])
    end
  end

  describe "DELETE /api/packages/:name/releases/:version/docs" do
    test "delete release with docs", %{user: user} do
      package = insert(:package, package_owners: [build(:package_owner, user: user)])
      insert(:release, package: package, version: "0.0.1")

      publish_docs(user, package, "0.0.1", [{~c"index.html", "package v0.0.1"}])
      |> response(201)

      assert Hexpm.Repo.get_by!(assoc(package, :releases), version: "0.0.1").has_docs

      revert_release(user, package, "0.0.1")
      |> response(204)

      # Check release was deleted
      refute Hexpm.Repo.get_by(assoc(package, :releases), version: "0.0.1")
      refute Hexpm.Store.get(:repo_bucket, "docs/#{package.name}-0.0.1.tar.gz", [])

      # Check docs were deleted
      assert get(build_conn(), "/api/packages/#{package.name}/releases/0.0.1/docs").status in 400..499
    end

    test "delete docs", %{user: user} do
      package = insert(:package, package_owners: [build(:package_owner, user: user)])
      insert(:release, package: package, version: "0.0.1")

      publish_docs(user, package, "0.0.1", [{~c"index.html", "package v0.0.1"}])
      |> response(201)

      # Revert docs
      revert_docs(user, package, "0.0.1")
      |> response(204)

      # Check docs were deleted
      refute Hexpm.Repo.get_by(assoc(package, :releases), version: "0.0.1").has_docs
      refute Hexpm.Store.get(:repo_bucket, "docs/#{package.name}-0.0.1.tar.gz", [])

      [%{action: "docs.publish"}, log] = Hexpm.Repo.all(from(al in AuditLog, order_by: al.id))

      assert log.user_id == user.id
      assert log.action == "docs.revert"
      assert log.params["package"]["name"] == package.name
      assert log.params["release"]["version"] == "0.0.1"
    end
  end

  describe "DELETE /api/repos/:repository/packages/:name/releases/:version/docs" do
    test "delete docs authorizes", %{user: user1} do
      user2 = insert(:user)
      repository = insert(:repository)

      package =
        insert(
          :package,
          repository_id: repository.id,
          package_owners: [
            build(:package_owner, user: user1),
            build(:package_owner, user: user2)
          ]
        )

      insert(:release, package: package, version: "0.0.1")
      insert(:organization_user, organization: repository.organization, user: user1)

      publish_docs(user1, repository, package, "0.0.1", [{~c"index.html", "package v0.0.1"}])
      |> response(201)

      revert_docs(user2, repository, package, "0.0.1")
      |> response(404)

      assert Hexpm.Repo.get_by(assoc(package, :releases), version: "0.0.1").has_docs

      tar_key = "repos/#{repository.name}/docs/#{package.name}-0.0.1.tar.gz"
      assert Hexpm.Store.get(:repo_bucket, tar_key, [])
    end

    test "delete docs", %{user: user} do
      repository = insert(:repository)

      package =
        insert(
          :package,
          repository_id: repository.id,
          package_owners: [build(:package_owner, user: user)]
        )

      insert(:release, package: package, version: "0.0.1")
      insert(:organization_user, organization: repository.organization, user: user)

      publish_docs(user, repository, package, "0.0.1", [{~c"index.html", "package v0.0.1"}])
      |> response(201)

      revert_docs(user, repository, package, "0.0.1")
      |> response(204)

      refute Hexpm.Repo.get_by(assoc(package, :releases), version: "0.0.1").has_docs

      tar_key = "repos/#{repository.name}/docs/#{package.name}-0.0.1.tar.gz"
      refute Hexpm.Store.get(:repo_bucket, tar_key, [])
    end
  end

  test "a read-only key gets the same answer for a private release whether it exists or not",
       %{user: user} do
    repository = insert(:repository)
    package = insert(:package, repository_id: repository.id)
    insert(:release, package: package, version: "1.0.0", has_docs: true)
    key = key_for(user, [%{domain: "api", resource: "read"}])
    base = "/api/repos/#{repository.name}/packages"

    paths = [
      "#{base}/#{package.name}/releases/1.0.0/docs",
      "#{base}/#{package.name}/releases/2.0.0/docs",
      "#{base}/no_such_package/releases/1.0.0/docs"
    ]

    requests = [&get/2, &post(&1, &2, "docs"), &delete/2]

    for request <- requests do
      responses =
        for path <- paths do
          conn =
            build_conn()
            |> put_req_header("content-type", "application/octet-stream")
            |> put_req_header("authorization", key)
            |> request.(path)

          {conn.status, conn.resp_body}
        end

      assert [response, response, response] = responses
    end
  end

  defp publish_docs(user, %Package{name: name}, version, files) do
    body = create_tarball(files)

    build_conn()
    |> put_req_header("content-type", "application/octet-stream")
    |> put_req_header("authorization", key_for(user))
    |> post("/api/packages/#{name}/releases/#{version}/docs", body)
  end

  def revert_docs(user, %Package{name: package}, version) do
    build_conn()
    |> put_req_header("authorization", key_for(user))
    |> delete("/api/packages/#{package}/releases/#{version}/docs")
  end

  defp publish_docs(user, %Repository{name: repository}, %Package{name: package}, version, files) do
    body = create_tarball(files)

    build_conn()
    |> put_req_header("content-type", "application/octet-stream")
    |> put_req_header("authorization", key_for(user))
    |> post("/api/repos/#{repository}/packages/#{package}/releases/#{version}/docs", body)
  end

  def revert_docs(user, %Repository{name: repository}, %Package{name: package}, version) do
    build_conn()
    |> put_req_header("authorization", key_for(user))
    |> delete("/api/repos/#{repository}/packages/#{package}/releases/#{version}/docs")
  end

  def revert_release(user, %Package{name: package}, version) do
    build_conn()
    |> put_req_header("authorization", key_for(user))
    |> delete("/api/packages/#{package}/releases/#{version}")
  end

  defp create_tarball(files) do
    path = Path.join(Application.get_env(:hexpm, :tmp_dir), "release-docs.tar.gz")
    :ok = :erl_tar.create(String.to_charlist(path), files, [:compressed])
    File.read!(path)
  end
end
