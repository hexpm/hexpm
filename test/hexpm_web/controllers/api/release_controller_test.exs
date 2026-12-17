defmodule HexpmWeb.API.ReleaseControllerTest do
  use HexpmWeb.ConnCase

  alias Hexpm.Accounts.AuditLog
  alias Hexpm.Repository.{Owners, Package, RegistryBuilder, Release, Repository}

  # Staged publishing follows the Workload Identity flag, and these tests publish directly.
  setup do
    put_feature_flag(:workload_identity, mode: :off)
  end

  setup do
    user = insert(:user)
    repository = insert(:repository)
    package = insert(:package, package_owners: [build(:package_owner, user: user)])

    release =
      insert(:release,
        package: package,
        version: "0.0.1",
        has_docs: true,
        meta: build(:release_metadata, app: package.name)
      )

    %{
      user: user,
      repository: repository,
      organization: repository.organization,
      package: package,
      release: release
    }
  end

  describe "POST /api/packages/:name/releases" do
    test "create release and new package as user", %{user: user} do
      key = insert(:key, user: user)

      meta = %{
        name: Fake.sequence(:package),
        version: "1.0.0",
        description: "Domain-specific language.",
        extra: %{
          keywords: %{
            foo: "bar"
          }
        }
      }

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key.user_secret)
        |> post("/api/packages/#{meta.name}/releases", create_tar(meta))

      result = json_response(conn, 201)
      assert result["url"] =~ "api/packages/#{meta.name}/releases/1.0.0"
      assert result["html_url"] =~ "packages/#{meta.name}/1.0.0"
      assert result["publisher"]["username"] == user.username

      package = Hexpm.Repo.get_by!(Package, name: meta.name)
      package_owner = Hexpm.Repo.one!(assoc(package, :owners))
      assert package_owner.id == user.id

      Oban.drain_queue(queue: :registry)

      assert Hexpm.Store.get(:repo_bucket, "packages/#{package.name}", [])

      log = Hexpm.Repo.one!(AuditLog)
      assert log.user_id == user.id
      assert log.organization_id == nil
      assert log.key_id == key.id
      assert log.action == "release.publish"
      assert log.params["package"]["name"] == meta.name
      assert log.params["release"]["version"] == "1.0.0"
    end

    test "create release and new package as organization", %{organization: organization} do
      meta = %{
        name: Fake.sequence(:package),
        version: "1.0.0",
        description: "Domain-specific language."
      }

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(organization))
        |> post("/api/packages/#{meta.name}/releases", create_tar(meta))

      result = json_response(conn, 201)
      assert result["url"] =~ "api/packages/#{meta.name}/releases/1.0.0"
      assert result["html_url"] =~ "packages/#{meta.name}/1.0.0"
      assert result["publisher"]["username"] == organization.user.username

      package = Hexpm.Repo.get_by!(Package, name: meta.name)
      package_owner = Hexpm.Repo.one!(assoc(package, :owners))
      assert package_owner.id == organization.user.id

      Oban.drain_queue(queue: :registry)

      assert Hexpm.Store.get(:repo_bucket, "packages/#{package.name}", [])

      log = Hexpm.Repo.one!(AuditLog)
      assert log.user_id == nil
      assert log.organization_id == organization.id
      assert log.action == "release.publish"
      assert log.params["package"]["name"] == meta.name
      assert log.params["release"]["version"] == "1.0.0"
    end

    test "update package", %{user: user, package: package} do
      meta = %{name: package.name, version: "1.0.0", description: "awesomeness"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/packages/#{package.name}/releases", create_tar(meta))

      assert conn.status == 201
      result = json_response(conn, 201)
      assert result["url"] =~ "/api/packages/#{package.name}/releases/1.0.0"
      assert result["html_url"] =~ "packages/#{package.name}/1.0.0"

      assert Hexpm.Repo.get_by(Package, name: package.name).meta.description == "awesomeness"

      Oban.drain_queue(queue: :registry)

      assert Hexpm.Store.get(:repo_bucket, "packages/#{package.name}", [])
    end

    test "update package fails when version is invalid", %{user: user, package: package} do
      meta = %{name: package.name, version: "1.0-dev", description: "not-so-awesome"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/packages/#{package.name}/releases", create_tar(meta))

      assert conn.status == 422
      result = json_response(conn, 422)
      assert result["message"] =~ "Validation error"
      assert result["errors"] == %{"version" => "is invalid SemVer"}
    end

    test "create release checks if package name is correct", %{user: user, package: package} do
      meta = %{name: Fake.sequence(:package), version: "0.1.0", description: "description"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/packages/#{package.name}/releases", create_tar(meta))

      result = json_response(conn, 422)
      assert result["errors"]["name"] == "metadata does not match package name"

      meta = %{name: package.name, version: "1.0.0", description: "description"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/packages/#{Fake.sequence(:package)}/releases", create_tar(meta))

      result = json_response(conn, 422)
      assert result["errors"]["name"] == "metadata does not match package name"
    end

    test "create NEW package validates tarball name matches URL parameter", %{user: user} do
      url_name = Fake.sequence(:package)
      tarball_name = Fake.sequence(:package)
      meta = %{name: tarball_name, version: "1.0.0", description: "description"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/packages/#{url_name}/releases", create_tar(meta))

      result = json_response(conn, 422)
      assert result["errors"]["name"] == "metadata does not match package name"

      # Package should NOT be created with either name
      refute Hexpm.Repo.get_by(Package, name: url_name)
      refute Hexpm.Repo.get_by(Package, name: tarball_name)
    end

    test "create release as deactivated user", %{user: user} do
      Ecto.Changeset.change(user, deactivated_at: DateTime.utc_now()) |> Repo.update!()
      key = insert(:key, user: user)

      meta = %{
        name: Fake.sequence(:package),
        version: "1.0.0",
        description: "Domain-specific language."
      }

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key.user_secret)
        |> post("/api/packages/#{meta.name}/releases", create_tar(meta))

      assert json_response(conn, 400)
    end

    test "refuses an unauthorized caller before reading the body", %{package: package} do
      meta = %{name: package.name, version: "0.1.0", description: "description"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(insert(:user)))
        |> post("/api/packages/#{package.name}/releases", create_tar(meta))

      assert json_response(conn, 403)
      refute Map.has_key?(conn.params, "body")
    end
  end

  describe "POST /api/publish?owner=ORGANIZATION" do
    test "creates the package owned by the organization", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "write")
      meta = %{name: Fake.sequence(:package), version: "1.0.0", description: "Description"}

      build_conn()
      |> publish_as(user, "/api/publish?owner=#{organization.name}", meta)
      |> json_response(201)

      package = Repo.get_by!(Package, name: meta.name)
      assert [owner] = Repo.all(assoc(package, :package_owners))
      assert owner.user_id == organization.user.id
      assert owner.level == "full"
      assert Repo.get_by!(Release, package_id: package.id).publisher_id == user.id
    end

    test "creates the package owned by the organization from the package path", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "admin")
      meta = %{name: Fake.sequence(:package), version: "1.0.0", description: "Description"}
      path = "/api/packages/#{meta.name}/releases?owner=#{organization.name}"

      build_conn()
      |> publish_as(user, path, meta)
      |> json_response(201)

      package = Repo.get_by!(Package, name: meta.name)
      assert [owner] = Repo.all(assoc(package, :owners))
      assert owner.id == organization.user.id
    end

    test "requires write access to the organization", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user, role: "read")
      meta = %{name: Fake.sequence(:package), version: "1.0.0", description: "Description"}

      result =
        build_conn()
        |> publish_as(user, "/api/publish?owner=#{organization.name}", meta)
        |> json_response(422)

      assert result["errors"]["owner"] == "must be an organization where you have write access"
      refute Repo.get_by(Package, name: meta.name)
    end

    test "requires membership of the organization", %{user: user, organization: organization} do
      meta = %{name: Fake.sequence(:package), version: "1.0.0", description: "Description"}

      result =
        build_conn()
        |> publish_as(user, "/api/publish?owner=#{organization.name}", meta)
        |> json_response(422)

      assert result["errors"]["owner"] == "must be an organization where you have write access"
      refute Repo.get_by(Package, name: meta.name)
    end

    test "refuses an organization that doesn't exist", %{user: user} do
      meta = %{name: Fake.sequence(:package), version: "1.0.0", description: "Description"}

      result =
        build_conn()
        |> publish_as(user, "/api/publish?owner=#{Fake.sequence(:package)}", meta)
        |> json_response(422)

      assert result["errors"]["owner"] == "doesn't exist"
      refute Repo.get_by(Package, name: meta.name)
    end

    test "refuses an existing package", %{user: user, package: package, organization: org} do
      insert(:organization_user, organization: org, user: user, role: "write")
      meta = %{name: package.name, version: "1.0.0", description: "Description"}

      result =
        build_conn()
        |> publish_as(user, "/api/publish?owner=#{org.name}", meta)
        |> json_response(422)

      assert result["errors"]["owner"] == "can only be set when the package is created"
      assert [owner] = Repo.all(assoc(package, :owners))
      assert owner.id == user.id
    end

    test "refuses an organization key", %{organization: organization} do
      meta = %{name: Fake.sequence(:package), version: "1.0.0", description: "Description"}

      result =
        build_conn()
        |> publish_as(organization, "/api/publish?owner=#{organization.name}", meta)
        |> json_response(422)

      assert result["errors"]["owner"] == "can only be set when a user publishes the package"
      refute Repo.get_by(Package, name: meta.name)
    end

    test "refuses a package in an organization's repository", %{
      user: user,
      repository: repository,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "write")
      meta = %{name: Fake.sequence(:package), version: "1.0.0", description: "Description"}
      path = "/api/repos/#{repository.name}/publish?owner=#{organization.name}"

      result =
        build_conn()
        |> publish_as(user, path, meta)
        |> json_response(422)

      assert result["errors"]["owner"] ==
               "can only be set for packages in the hexpm repository"

      refute Repo.get_by(Package, name: meta.name)
    end
  end

  describe "POST /api/publish" do
    test "create release and new package as user", %{user: user} do
      meta = %{
        name: Fake.sequence(:package),
        version: "1.0.0",
        description: "Domain-specific language."
      }

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", create_tar(meta))

      result = json_response(conn, 201)
      assert result["url"] =~ "api/packages/#{meta.name}/releases/1.0.0"
      assert result["html_url"] =~ "packages/#{meta.name}/1.0.0"

      package = Hexpm.Repo.get_by!(Package, name: meta.name)
      package_owner = Hexpm.Repo.one!(assoc(package, :owners))
      assert package_owner.id == user.id

      log = Hexpm.Repo.one!(AuditLog)
      assert log.user_id == user.id
      assert log.organization_id == nil
      assert log.action == "release.publish"
      assert log.params["package"]["name"] == meta.name
      assert log.params["release"]["version"] == "1.0.0"
    end

    test "create release and new package as organzation", %{organization: organization} do
      meta = %{
        name: Fake.sequence(:package),
        version: "1.0.0",
        description: "Domain-specific language."
      }

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(organization))
        |> post("/api/publish", create_tar(meta))

      result = json_response(conn, 201)
      assert result["url"] =~ "api/packages/#{meta.name}/releases/1.0.0"
      assert result["html_url"] =~ "packages/#{meta.name}/1.0.0"

      package = Hexpm.Repo.get_by!(Package, name: meta.name)
      package_owner = Hexpm.Repo.one!(assoc(package, :owners))
      assert package_owner.id == organization.user.id

      log = Hexpm.Repo.one!(AuditLog)
      assert log.user_id == nil
      assert log.organization_id == organization.id
      assert log.action == "release.publish"
      assert log.params["package"]["name"] == meta.name
      assert log.params["release"]["version"] == "1.0.0"
    end

    test "update package", %{user: user, package: package} do
      meta = %{name: package.name, version: "1.0.0", description: "awesomeness"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", create_tar(meta))

      assert conn.status == 201
      result = json_response(conn, 201)
      assert result["url"] =~ "/api/packages/#{package.name}/releases/1.0.0"
      assert result["html_url"] =~ "packages/#{package.name}/1.0.0"

      assert Hexpm.Repo.get_by(Package, name: package.name).meta.description == "awesomeness"
    end

    for name <- ["decimal\n", "decimal ", "decimal\t"] do
      test "rejects package name #{inspect(name)}", %{user: user} do
        meta = %{name: unquote(name), version: "1.0.0", description: "description"}

        conn =
          build_conn()
          |> put_req_header("content-type", "application/octet-stream")
          |> put_req_header("authorization", key_for(user))
          |> post("/api/publish", create_tar(meta))

        result = json_response(conn, 422)
        assert result["errors"]["name"] == "has invalid format"
        refute Hexpm.Repo.get_by(Package, name: unquote(name))
      end
    end

    test "keeps the upload under its repository, name and version", %{user: user} do
      meta = %{name: Fake.sequence(:package), version: "1.0.0", description: "description"}

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/publish", create_tar(meta))
      |> json_response(201)

      assert [key] = :repo_bucket |> Hexpm.Store.list("debug/tarballs/") |> Enum.to_list()
      assert key =~ ~r"\Adebug/tarballs/hexpm-#{meta.name}-1\.0\.0-[0-9a-f]{16}\.tar\.gz\z"
    end

    test "keeps the upload of an invalid name without the name", %{user: user} do
      metadata = %{
        "name" => "x/../../../tarballs/evil",
        "version" => "1.0.0",
        "app" => "app",
        "description" => "description",
        "licenses" => ["Apache-2.0"],
        "build_tools" => ["mix"],
        "files" => ["mix.exs"],
        "requirements" => %{}
      }

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/publish", create_tar_with_raw_metadata(metadata))
      |> json_response(422)

      assert [key] = :repo_bucket |> Hexpm.Store.list("debug/") |> Enum.to_list()
      assert key =~ ~r"\Adebug/tarballs/hexpm-[0-9a-f]{16}\.tar\.gz\z"
    end

    test "rejects release with escaping symlink", %{user: user} do
      meta = %{name: Fake.sequence(:package), version: "1.0.0", description: "description"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", create_tar_with_symlink(meta, "README.md", "../../README.md"))

      result = json_response(conn, 422)

      assert result["errors"]["tar"] ==
               "unsafe symlink in tarball: README.md -> ../../README.md"

      refute Hexpm.Repo.get_by(Package, name: meta.name)
    end

    test "rejects release with escaping path", %{user: user} do
      meta = %{name: Fake.sequence(:package), version: "1.0.0", description: "description"}
      tarball = create_tar(meta, [{"../outside", "outside"}])

      assert_unsafe_path(tarball)

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", tarball)

      result = json_response(conn, 422)
      assert result["errors"]["tar"] =~ "The path points above the current working directory"
      refute Hexpm.Repo.get_by(Package, name: meta.name)
    end

    test "rejects release with more than 10,000 files", %{user: user} do
      meta = %{
        name: Fake.sequence(:package),
        version: "1.0.0",
        description: "description",
        files: ["lib"]
      }

      files = for i <- 1..10_001, do: {"lib/file#{i}.ex", ""}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", create_tar(meta, files))

      assert json_response(conn, 422)["errors"] == %{"tar" => "tarball has more than 10000 files"}
      refute Hexpm.Repo.get_by(Package, name: meta.name)
    end

    test "rejects release with unexpected files in the outer tarball", %{user: user} do
      meta = %{name: Fake.sequence(:package), version: "1.0.0", description: "description"}
      tarball = create_tar(meta)
      tarball = binary_part(tarball, 0, byte_size(tarball) - 1024)

      tarball =
        tarball <> Hexpm.TarballHelpers.tar_entry("dir/", ?5) <> Hexpm.TarballHelpers.tar_end()

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", tarball)

      assert json_response(conn, 422)["errors"] == %{
               "tar" => "unsupported file type in tarball: dir (directory)"
             }

      refute Hexpm.Repo.get_by(Package, name: meta.name)
    end

    test "removes extracted contents that leave a directory without owner permissions", %{
      user: user
    } do
      meta = %{name: Fake.sequence(:package), version: "1.0.0", description: "description"}
      dir = "dir-#{System.unique_integer([:positive])}"

      contents =
        :zlib.gzip([
          Hexpm.TarballHelpers.tar_entry("mix.exs", ?0, "mix.exs"),
          Hexpm.TarballHelpers.tar_entry("#{dir}/", ?5, "", 0o300),
          Hexpm.TarballHelpers.tar_entry("#{dir}/file", ?0, "file"),
          Hexpm.TarballHelpers.tar_end()
        ])

      {:ok, outer} = :erl_tar.extract({:binary, create_tar(meta)}, [:memory])
      outer = Map.new(outer)
      checksum = :crypto.hash(:sha256, [outer[~c"VERSION"], outer[~c"metadata.config"], contents])
      path = Path.join(Application.get_env(:hexpm, :tmp_dir), "#{dir}.tar")

      :ok =
        :erl_tar.create(to_charlist(path), [
          {~c"VERSION", outer[~c"VERSION"]},
          {~c"CHECKSUM", Base.encode16(checksum)},
          {~c"metadata.config", outer[~c"metadata.config"]},
          {~c"contents.tar.gz", contents}
        ])

      extracted = Path.join([Application.get_env(:hexpm, :tmp_dir), "release-tarball-*", dir])

      on_exit(fn ->
        for path <- Path.wildcard(extracted) do
          File.chmod!(path, 0o700)
          File.rm_rf!(Path.dirname(path))
        end
      end)

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", File.read!(path))

      assert json_response(conn, 201)
      assert Path.wildcard(extracted) == []
    end

    test "rejects release with a repeated name in the outer tarball", %{user: user} do
      meta = %{name: Fake.sequence(:package), version: "1.0.0", description: "description"}
      tarball = create_tar(meta)
      {:ok, outer} = :erl_tar.extract({:binary, tarball}, [:memory])
      {_, contents} = List.keyfind(outer, ~c"contents.tar.gz", 0)
      tarball = binary_part(tarball, 0, byte_size(tarball) - 1024)

      tarball =
        tarball <>
          Hexpm.TarballHelpers.tar_entry("Contents.tar.gz", ?0, contents) <>
          Hexpm.TarballHelpers.tar_end()

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", tarball)

      assert json_response(conn, 422)["errors"] == %{
               "tar" => "duplicate file in tarball: Contents.tar.gz"
             }

      refute Hexpm.Repo.get_by(Package, name: meta.name)
    end

    test "authenticates before extracting release contents" do
      meta = %{name: Fake.sequence(:package), version: "1.0.0", description: "description"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> post("/api/publish", create_tar(meta, [{"../outside", "outside"}]))

      result = json_response(conn, 401)
      assert result["message"] == "missing authentication information"
      refute Hexpm.Repo.get_by(Package, name: meta.name)
    end

    test "refuses a caller with no credential before reading the body" do
      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> post("/api/publish", "not a tarball")

      assert json_response(conn, 401)["message"] == "missing authentication information"
      refute Map.has_key?(conn.params, "body")
    end

    test "refuses a caller with no credential before sending 100 Continue" do
      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("expect", "100-continue")
        |> put_req_header("content-length", "13")
        |> post("/api/publish", "not a tarball")

      assert json_response(conn, 401)["message"] == "missing authentication information"
      assert Plug.Test.sent_informs(conn) == []
      refute Map.has_key?(conn.params, "body")
    end

    test "refuses a metadata name or version that isn't a string of at most 255 bytes", %{
      user: user
    } do
      metadata = %{
        "name" => Fake.sequence(:package),
        "version" => "1.0.0",
        "app" => "app",
        "description" => "description",
        "licenses" => ["Apache-2.0"],
        "build_tools" => ["mix"],
        "files" => ["mix.exs"],
        "requirements" => %{}
      }

      invalid = [
        {"name", 123},
        {"version", 123},
        {"version", "1.0.0-" <> String.duplicate("a", 250)}
      ]

      for {field, value} <- invalid do
        conn =
          build_conn()
          |> put_req_header("content-type", "application/octet-stream")
          |> put_req_header("authorization", key_for(user))
          |> post("/api/publish", create_tar_with_raw_metadata(Map.put(metadata, field, value)))

        assert json_response(conn, 422)["errors"] == %{
                 "tar" => "metadata #{field} must be a string of at most 255 bytes"
               }
      end

      refute Hexpm.Repo.get_by(Package, name: metadata["name"])
    end

    test "refuses metadata text Postgres can't store", %{user: user} do
      metadata = %{
        "name" => Fake.sequence(:package),
        "version" => "1.0.0",
        "app" => "app",
        "description" => "description",
        "licenses" => ["Apache-2.0"],
        "build_tools" => ["mix"],
        "files" => ["mix.exs"],
        "requirements" => %{}
      }

      invalid = [
        {"description", "a\0b"},
        {"description", <<"a", 255, "b">>},
        {"links", %{"GitHub" => "https://github.com/a\0b"}},
        {"licenses", ["MIT\0"]},
        {"app", "a\0pp"},
        {"requirements",
         %{"decimal" => %{"app" => "a\0pp", "requirement" => "~> 2.0", "optional" => false}}}
      ]

      for {field, value} <- invalid do
        conn =
          build_conn()
          |> put_req_header("content-type", "application/octet-stream")
          |> put_req_header("authorization", key_for(user))
          |> post("/api/publish", create_tar_with_raw_metadata(Map.put(metadata, field, value)))

        assert json_response(conn, 422)["errors"] == %{
                 "tar" => "metadata must be valid UTF-8 without NUL bytes"
               }
      end
    end

    test "refuses metadata containing structs", %{user: user} do
      metadata = %{
        "name" => Fake.sequence(:package),
        "version" => "1.0.0",
        "app" => "app",
        "description" => "description",
        "licenses" => ["Apache-2.0"],
        "build_tools" => ["mix"],
        "files" => ["mix.exs"],
        "requirements" => %{}
      }

      struct = %{__struct__: URI, host: "example.com"}

      for {field, value} <- [
            {"requirements", struct},
            {"requirements", %{"decimal" => struct}},
            {"links", %{"GitHub" => struct}},
            {"extra", %{"key" => [struct]}}
          ] do
        conn =
          build_conn()
          |> put_req_header("content-type", "application/octet-stream")
          |> put_req_header("authorization", key_for(user))
          |> post("/api/publish", create_tar_with_raw_metadata(Map.put(metadata, field, value)))

        assert json_response(conn, 422)["errors"] == %{
                 "tar" => "metadata must not contain Elixir structs"
               }
      end

      refute Hexpm.Repo.get_by(Package, name: metadata["name"])
    end

    test "accepts release with internal symlink", %{user: user} do
      meta = %{name: Fake.sequence(:package), version: "1.0.0", description: "description"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", create_tar_with_symlink(meta, "dir/link", "../README.md"))

      result = json_response(conn, 201)
      assert result["version"] == "1.0.0"
      assert Hexpm.Repo.get_by(Package, name: meta.name)
    end

    test "create new package authorizes with package key permission", %{
      user: user,
      package: package,
      release: release
    } do
      permissions = [%{domain: "package", resource: package.name}]
      key = key_for(user, permissions)
      meta = %{name: package.name, version: "0.1.0", description: "description"}
      Hexpm.Repo.delete!(release)
      Hexpm.Repo.delete!(package)

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key)
      |> post("/api/publish", create_tar(meta))
      |> json_response(401)
    end

    test "create release authorizes with package key permission", %{
      user: user,
      package: package
    } do
      permissions = [%{domain: "package", resource: package.name}]
      key = key_for(user, permissions)
      meta = %{name: package.name, version: "0.1.0", description: "description"}

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key)
      |> post("/api/publish", create_tar(meta))
      |> json_response(201)
    end

    test "create release authorizes with package key permission after ownership removal", %{
      user: user,
      package: package
    } do
      permissions = [%{domain: "package", resource: package.name}]
      key = key_for(user, permissions)
      meta = %{name: package.name, version: "0.1.0", description: "description"}
      Hexpm.Repo.delete!(Owners.get(package, user))

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key)
      |> post("/api/publish", create_tar(meta))
      |> json_response(403)
    end

    test "create release authorizes existing package", %{package: package} do
      other_user = insert(:user)
      meta = %{name: package.name, version: "0.1.0", description: "description"}

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(other_user))
      |> post("/api/publish", create_tar(meta))
      |> json_response(403)
    end

    test "create release authorizes" do
      meta = %{name: Fake.sequence(:package), version: "0.1.0", description: "description"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", "WRONG")
        |> post("/api/publish", create_tar(meta))

      assert conn.status == 401
      assert get_resp_header(conn, "www-authenticate") == [~s(Bearer realm="hex")]
    end

    test "update package authorizes", %{package: package} do
      meta = %{name: package.name, version: "1.0.0", description: "Domain-specific language."}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", "WRONG")
        |> post("/api/publish", create_tar(meta))

      assert conn.status == 401
      assert get_resp_header(conn, "www-authenticate") == [~s(Bearer realm="hex")]
    end

    test "organization owned package", %{user: user, organization: organization} do
      package =
        insert(
          :package,
          package_owners: [build(:package_owner, user: organization.user)]
        )

      meta = %{name: package.name, version: "1.0.0", description: "Domain-specific language."}

      insert(:organization_user, organization: organization, user: user, role: "write")

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/publish", create_tar(meta))
      |> json_response(201)
    end

    test "organization owned package authorizes", %{user: user, organization: organization} do
      package =
        insert(
          :package,
          package_owners: [build(:package_owner, user: organization.user)]
        )

      meta = %{name: package.name, version: "1.0.0", description: "Domain-specific language."}

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/publish", create_tar(meta))
      |> json_response(403)
    end

    test "organization owned package requires write permission", %{
      user: user,
      organization: organization
    } do
      package =
        insert(
          :package,
          package_owners: [build(:package_owner, user: organization.user)]
        )

      meta = %{name: package.name, version: "1.0.0", description: "Domain-specific language."}

      insert(:organization_user, organization: organization, user: user, role: "read")

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/publish", create_tar(meta))
      |> json_response(403)
    end

    test "organization can publish package", %{organization: organization} do
      package =
        insert(
          :package,
          package_owners: [build(:package_owner, user: organization.user)]
        )

      meta = %{name: package.name, version: "1.0.0", description: "Domain-specific language."}

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(organization))
      |> post("/api/publish", create_tar(meta))
      |> json_response(201)
    end

    test "create package validates", %{user: user, package: package} do
      meta = %{name: package.name, version: "1.0.0", links: "invalid", description: "description"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", create_tar(meta))

      result = json_response(conn, 422)
      assert result["errors"]["meta"]["links"] == "expected type map(string)"
    end

    test "create package casts proplist metadata", %{user: user, package: package} do
      meta = %{
        name: package.name,
        version: "1.0.0",
        links: %{"link" => "http://localhost"},
        extra: %{"key" => "value"},
        description: "description"
      }

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", create_tar(meta))

      json_response(conn, 201)
      package = Hexpm.Repo.get_by!(Package, name: package.name)
      assert package.meta.links == %{"link" => "http://localhost"}
      assert package.meta.extra == %{"key" => "value"}
    end

    test "create releases", %{user: user} do
      meta = %{
        name: Fake.sequence(:package),
        app: "other",
        version: "0.0.1",
        description: "description"
      }

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/packages/#{meta.name}/releases", create_tar(meta))

      result = json_response(conn, 201)
      assert result["meta"]["app"] == "other"
      assert result["url"] =~ "/api/packages/#{meta.name}/releases/0.0.1"
      assert result["html_url"] =~ "packages/#{meta.name}/0.0.1"

      meta = %{name: meta.name, version: "0.0.2", description: "description"}

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/publish", create_tar(meta))
      |> json_response(201)

      package = Hexpm.Repo.get_by!(Package, name: meta.name)
      package_id = package.id

      assert [
               %Release{package_id: ^package_id, version: %Version{major: 0, minor: 0, patch: 2}},
               %Release{package_id: ^package_id, version: %Version{major: 0, minor: 0, patch: 1}}
             ] = Release.all(package) |> Hexpm.Repo.all() |> Release.sort()

      Hexpm.Repo.get_by!(assoc(package, :releases), version: "0.0.1")
    end

    test "create release also creates package", %{user: user} do
      meta = %{name: Fake.sequence(:package), version: "1.0.0", description: "Web framework"}

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/publish", create_tar(meta))
      |> json_response(201)

      Hexpm.Repo.get_by!(Package, name: meta.name)
    end

    test "source metadata survives a docs upload and is cleared by package replacement", %{
      user: user
    } do
      name = Fake.sequence(:package)
      pattern = "https://github.com/acme/demo/blob/v1.0.0/%{path}"
      paths = [["README.md", "examples", "examples", "directory"]]

      meta = %{
        "name" => name,
        "app" => name,
        "version" => "1.0.0",
        "description" => "Demo",
        "build_tools" => ["mix"],
        "licenses" => ["MIT"],
        "files" => ["README.md"],
        "source_url" => "https://github.com/acme/demo",
        "source_ref" => "v1.0.0",
        "source_directory" => "apps/demo",
        "links" => %{
          "GitHub" => "https://github.com/acme/demo/",
          "Issues" => "https://github.com/acme/demo/issues"
        },
        "source_url_pattern" => pattern,
        "source_paths" => paths,
        "requirements" => %{}
      }

      {:ok, %{tarball: tar}} =
        :hex_tarball.create(meta, [{~c"README.md", "[Examples](examples)"}])

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))

      result = conn |> post("/api/publish", tar) |> json_response(201)
      assert result["meta"]["source_url"] == meta["source_url"]
      assert result["meta"]["source_ref"] == meta["source_ref"]
      assert result["meta"]["source_directory"] == meta["source_directory"]
      package = build_conn() |> get("/api/packages/#{name}") |> json_response(200)
      assert package["meta"]["source_url"] == meta["source_url"]
      assert package["meta"]["links"] == meta["links"]
      html = build_conn() |> get("/packages/#{name}") |> html_response(200)
      assert html =~ ~r/href="https:\/\/github.com\/acme\/demo"[^>]*>\s*Source\s*</
      refute html =~ ~s(href="https://github.com/acme/demo/")
      assert html =~ ~s(href="https://github.com/acme/demo/issues")
      release = fn -> Hexpm.Repository.Releases.get("hexpm", name, "1.0.0") end
      assert release.().meta.source_url_pattern == pattern
      assert release.().meta.source_paths == paths

      {:ok, docs} = :hex_tarball.create_docs([{~c"index.html", "Docs"}])
      conn |> post("/api/packages/#{name}/releases/1.0.0/docs", docs) |> response(201)
      assert release.().meta.source_paths == paths
      assert release.().meta.source_url_pattern == pattern

      replacement = create_tar(%{name: name, version: "1.0.0", description: "Updated"})
      conn |> post("/api/publish?replace=true", replacement) |> json_response(200)
      package = build_conn() |> get("/api/packages/#{name}") |> json_response(200)
      refute Map.has_key?(package["meta"], "source_url")
      assert release.().meta.source_url == nil
      assert release.().meta.source_ref == nil
      assert release.().meta.source_directory == nil
      assert release.().meta.source_url_pattern == nil
      assert release.().meta.source_paths == nil
    end

    test "update release", %{user: user} do
      meta = %{name: Fake.sequence(:package), version: "0.0.1", description: "description"}

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/packages/#{meta.name}/releases", create_tar(meta))
      |> json_response(201)

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/publish?replace=true", create_tar(meta))
      |> json_response(200)

      package = Hexpm.Repo.get_by!(Package, name: meta.name)
      Hexpm.Repo.get_by!(assoc(package, :releases), version: "0.0.1")

      assert [%AuditLog{action: "release.publish"}, %AuditLog{action: "release.publish"}] =
               Hexpm.Repo.all(AuditLog)
    end

    test "update release with different and unresolved requirements", %{
      user: user,
      package: package
    } do
      name = Fake.sequence(:package)
      reqs = [%{name: package.name, requirement: "~> 0.0.1", app: "app", optional: false}]
      meta = %{name: name, version: "0.0.1", requirements: reqs, description: "description"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", create_tar(meta))

      result = json_response(conn, 201)

      assert result["requirements"] == %{
               package.name => %{"app" => "app", "optional" => false, "requirement" => "~> 0.0.1"}
             }
    end

    test "default to replace release if replace option is not set", %{
      user: user,
      package: package
    } do
      meta = %{name: package.name, version: "0.0.1", description: "description"}

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/publish", create_tar(meta))
      |> json_response(200)
    end

    test "can update release within package 24 hour grace period", %{
      user: user,
      package: package,
      release: release
    } do
      datetime =
        NaiveDateTime.utc_now()
        |> NaiveDateTime.add(-10000, :second)
        |> DateTime.from_naive!("Etc/UTC")

      Ecto.Changeset.change(package, inserted_at: datetime)
      |> Hexpm.Repo.update!()

      Ecto.Changeset.change(release, inserted_at: datetime)
      |> Hexpm.Repo.update!()

      meta = %{name: package.name, version: "0.0.1", description: "description"}

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/publish?replace=true", create_tar(meta))
      |> json_response(200)
    end

    test "can update release within release one hour grace period", %{
      user: user,
      package: package
    } do
      datetime =
        NaiveDateTime.utc_now()
        |> NaiveDateTime.add(-100_000, :second)
        |> DateTime.from_naive!("Etc/UTC")

      Ecto.Changeset.change(package, inserted_at: datetime)
      |> Hexpm.Repo.update!()

      meta = %{name: package.name, version: "0.0.1", description: "description"}

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/publish?replace=true", create_tar(meta))
      |> json_response(200)
    end

    test "cannot update release after package 24 hour grace period", %{
      user: user,
      package: package,
      release: release
    } do
      Ecto.Changeset.change(package, inserted_at: %{DateTime.utc_now() | year: 2000})
      |> Hexpm.Repo.update!()

      Ecto.Changeset.change(release, inserted_at: %{DateTime.utc_now() | year: 2000})
      |> Hexpm.Repo.update!()

      meta = %{name: package.name, version: "0.0.1", description: "description"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish?replace=true", create_tar(meta))

      result = json_response(conn, 422)

      assert result["errors"]["inserted_at"] ==
               "can only modify a release up to one hour after publication"
    end

    test "cannot update release after release one hour grace period", %{
      user: user,
      package: package,
      release: release
    } do
      Ecto.Changeset.change(package, inserted_at: %{DateTime.utc_now() | year: 2000})
      |> Hexpm.Repo.update!()

      datetime =
        NaiveDateTime.utc_now()
        |> NaiveDateTime.add(-72000, :second)
        |> DateTime.from_naive!("Etc/UTC")

      Ecto.Changeset.change(release, inserted_at: datetime)
      |> Hexpm.Repo.update!()

      meta = %{name: package.name, version: "0.0.1", description: "description"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish?replace=true", create_tar(meta))

      result = json_response(conn, 422)

      assert result["errors"]["inserted_at"] ==
               "can only modify a release up to one hour after publication"
    end

    test "cannot update release without replace flag", %{
      user: user,
      package: package
    } do
      meta = %{name: package.name, version: "0.0.1", description: "description"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish?replace=false", create_tar(meta))

      result = json_response(conn, 422)

      assert result["errors"]["inserted_at"] ==
               "must include the --replace flag to update an existing release"
    end

    test "create releases with requirements", %{user: user, package: package} do
      reqs = [%{name: package.name, requirement: "~> 0.0.1", app: "app", optional: false}]

      meta = %{
        name: Fake.sequence(:package),
        version: "0.0.1",
        requirements: reqs,
        description: "description"
      }

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", create_tar(meta))

      result = json_response(conn, 201)

      assert result["requirements"] == %{
               package.name => %{"app" => "app", "optional" => false, "requirement" => "~> 0.0.1"}
             }

      release =
        Hexpm.Repo.get_by!(Package, name: meta.name)
        |> assoc(:releases)
        |> Hexpm.Repo.get_by!(version: "0.0.1")
        |> Hexpm.Repo.preload(:requirements)

      assert [%{app: "app", requirement: "~> 0.0.1", optional: false}] = release.requirements
    end

    test "create releases with requirements as a map", %{user: user, package: package} do
      other = insert(:package)

      reqs = %{
        package.name => %{app: package.name, requirement: "~> 0.0.1", optional: false},
        other.name => %{app: other.name, requirement: "~> 0.0.1", optional: true}
      }

      meta = %{
        name: Fake.sequence(:package),
        version: "0.0.1",
        requirements: reqs,
        description: "description"
      }

      result =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", create_tar(meta))
        |> json_response(201)

      assert result["requirements"] == %{
               package.name => %{
                 "app" => package.name,
                 "optional" => false,
                 "requirement" => "~> 0.0.1"
               },
               other.name => %{
                 "app" => other.name,
                 "optional" => true,
                 "requirement" => "~> 0.0.1"
               }
             }
    end

    test "create releases with too many requirements", %{user: user} do
      reqs =
        Map.new(1..501, fn i ->
          {"dep_#{i}", %{requirement: "~> 0.0.1", app: "dep_#{i}", optional: false}}
        end)

      meta = %{
        name: Fake.sequence(:package),
        version: "0.0.1",
        requirements: reqs,
        description: "description"
      }

      result =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", create_tar(meta))
        |> json_response(422)

      assert result["errors"]["requirements"] == "should have at most 500 item(s)"
      refute Hexpm.Repo.get_by(Package, name: meta.name)
    end

    test "create releases with duplicate requirements", %{user: user, package: package} do
      name = Fake.sequence(:package)

      req = %{
        "name" => package.name,
        "requirement" => "~> 0.0.1",
        "app" => package.name,
        "optional" => false
      }

      metadata = %{
        "name" => name,
        "app" => name,
        "version" => "0.0.1",
        "description" => "description",
        "licenses" => ["Apache-2.0"],
        "build_tools" => ["mix"],
        "files" => ["mix.exs"],
        "requirements" => [req, req, req]
      }

      result =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", create_tar_with_raw_metadata(metadata))
        |> json_response(422)

      assert result["errors"]["requirements"] ==
               ~s(has duplicate requirement "#{package.name}")

      refute Hexpm.Repo.get_by(Package, name: name)
    end

    test "create releases with requirements validates requirement", %{
      user: user,
      package: package
    } do
      reqs = [%{name: package.name, requirement: "~> invalid", app: "app", optional: false}]

      meta = %{
        name: Fake.sequence(:package),
        version: "0.0.1",
        requirements: reqs,
        description: "description"
      }

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", create_tar(meta))

      result = json_response(conn, 422)

      assert result["errors"]["requirements"][package.name] ==
               ~s(invalid requirement: "~> invalid")
    end

    test "create releases with requirements validates package name", %{user: user} do
      reqs = [%{name: "nonexistant_package", requirement: "~> 1.0", app: "app", optional: false}]

      meta = %{
        name: Fake.sequence(:package),
        version: "0.0.1",
        requirements: reqs,
        description: "description"
      }

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", create_tar(meta))

      result = json_response(conn, 422)

      assert result["errors"]["requirements"]["nonexistant_package"] ==
               "package does not exist in repository \"hexpm\""
    end

    test "create releases with requirements in another repository", %{user: user} do
      repository = insert(:repository)
      package = insert(:package, repository_id: repository.id)

      for name <- [package.name, "nonexistant_package"] do
        reqs = [
          %{
            name: name,
            repository: repository.name,
            requirement: "~> 1.0",
            app: "app",
            optional: false
          }
        ]

        meta = %{
          name: Fake.sequence(:package),
          version: "0.0.1",
          requirements: reqs,
          description: "description"
        }

        conn =
          build_conn()
          |> put_req_header("content-type", "application/octet-stream")
          |> put_req_header("authorization", key_for(user))
          |> post("/api/publish", create_tar(meta))

        result = json_response(conn, 422)

        assert result["errors"]["requirements"][name] ==
                 ~s(dependencies can only belong to public repository "hexpm", got: "#{repository.name}")
      end
    end

    for app <- [
          "app\n",
          "app ",
          "app\t",
          "../app",
          "/app",
          "app/..",
          "app\\..",
          "..",
          ".",
          ".app",
          "_app",
          "1app",
          "-app"
        ] do
      test "rejects app name #{inspect(app)}", %{user: user} do
        meta = %{
          name: Fake.sequence(:package),
          app: unquote(app),
          version: "0.0.1",
          description: "description"
        }

        conn =
          build_conn()
          |> put_req_header("content-type", "application/octet-stream")
          |> put_req_header("authorization", key_for(user))
          |> post("/api/publish", create_tar(meta))

        result = json_response(conn, 422)
        assert result["errors"]["meta"]["app"] == "has invalid format"
      end

      test "rejects requirement app name #{inspect(app)}", %{user: user, package: package} do
        reqs = [
          %{name: package.name, requirement: "~> 0.0.1", app: unquote(app), optional: false}
        ]

        meta = %{
          name: Fake.sequence(:package),
          version: "0.0.1",
          requirements: reqs,
          description: "description"
        }

        conn =
          build_conn()
          |> put_req_header("content-type", "application/octet-stream")
          |> put_req_header("authorization", key_for(user))
          |> post("/api/publish", create_tar(meta))

        result = json_response(conn, 422)
        assert result["errors"]["requirements"][package.name] == "has invalid format"
      end
    end

    test "accepts app names with uppercase letters and hyphens", %{user: user, package: package} do
      reqs = [%{name: package.name, requirement: "~> 0.0.1", app: "lfe-Dep", optional: false}]

      meta = %{
        name: Fake.sequence(:package),
        app: "EventSourcing-DB",
        version: "0.0.1",
        requirements: reqs,
        description: "description"
      }

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish", create_tar(meta))

      result = json_response(conn, 201)
      assert result["meta"]["app"] == "EventSourcing-DB"
      assert result["requirements"][package.name]["app"] == "lfe-Dep"
    end

    test "create release updates new registry", %{user: user, package: package} do
      reqs = [%{name: package.name, app: "app", requirement: "~> 0.0.1", optional: false}]

      meta = %{
        name: Fake.sequence(:package),
        app: "app",
        version: "0.0.1",
        requirements: reqs,
        description: "description"
      }

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/publish", create_tar(meta))
      |> json_response(201)

      Oban.drain_queue(queue: :registry)

      assert Hexpm.Store.get(:repo_bucket, "packages/#{meta.name}", [])
    end

    test "create release with 100 Continue header", %{user: user} do
      meta = %{
        name: Fake.sequence(:package),
        version: "1.0.0",
        description: "Domain-specific language."
      }

      tarball = create_tar(meta)

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> put_req_header("expect", "100-continue")
        |> put_req_header("content-length", to_string(byte_size(tarball)))
        |> post("/api/publish", tarball)

      result = json_response(conn, 201)
      assert result["url"] =~ "api/packages/#{meta.name}/releases/1.0.0"
      assert result["html_url"] =~ "packages/#{meta.name}/1.0.0"

      package = Hexpm.Repo.get_by!(Package, name: meta.name)
      package_owner = Hexpm.Repo.one!(assoc(package, :owners))
      assert package_owner.id == user.id
    end
  end

  describe "POST /api/:repository/packages/:name/releases" do
    test "new package authorizes", %{user: user, repository: repository} do
      meta = %{
        name: Fake.sequence(:package),
        version: "1.0.0",
        description: "Domain-specific language."
      }

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post(
        "/api/repos/#{repository.name}/packages/#{meta.name}/releases",
        create_tar(meta)
      )
      |> json_response(404)
    end

    test "existing package authorizes", %{user: user, repository: repository} do
      package =
        insert(
          :package,
          repository_id: repository.id,
          package_owners: [build(:package_owner, user: user)]
        )

      meta = %{name: package.name, version: "1.0.0", description: "Domain-specific language."}

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post(
        "/api/repos/#{repository.name}/packages/#{meta.name}/releases",
        create_tar(meta)
      )
      |> json_response(404)
    end
  end

  describe "POST /api/repos/:repository/publish" do
    test "new package authorizes", %{user: user, repository: repository} do
      meta = %{
        name: Fake.sequence(:package),
        version: "1.0.0",
        description: "Domain-specific language."
      }

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/repos/#{repository.name}/publish", create_tar(meta))
      |> json_response(404)
    end

    test "existing package authorizes", %{user: user, repository: repository} do
      package =
        insert(
          :package,
          repository_id: repository.id,
          package_owners: [build(:package_owner, user: user)]
        )

      meta = %{name: package.name, version: "1.0.0", description: "Domain-specific language."}

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/repos/#{repository.name}/publish", create_tar(meta))
      |> json_response(404)
    end

    test "new package requires write permission", %{user: user, repository: repository} do
      insert(:organization_user, organization: repository.organization, user: user, role: "read")

      meta = %{
        name: Fake.sequence(:package),
        version: "1.0.0",
        description: "Domain-specific language."
      }

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/repos/#{repository.name}/publish", create_tar(meta))
      |> json_response(403)

      refute Hexpm.Repo.get_by(Package, name: meta.name)
    end

    test "organization needs to have active billing", %{user: user} do
      repository = insert(:repository, organization: build(:organization, billing_active: false))
      insert(:organization_user, organization: repository.organization, user: user, role: "write")

      meta = %{
        name: Fake.sequence(:package),
        version: "1.0.0",
        description: "Domain-specific language."
      }

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/repos/#{repository.name}/publish", create_tar(meta))
      |> json_response(403)

      refute Hexpm.Repo.get_by(Package, name: meta.name)
    end

    test "new package", %{user: user, repository: repository} do
      insert(:organization_user, organization: repository.organization, user: user, role: "write")

      meta = %{
        name: Fake.sequence(:package),
        version: "1.0.0",
        description: "Domain-specific language."
      }

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/repos/#{repository.name}/publish", create_tar(meta))

      result = json_response(conn, 201)

      assert result["url"] =~
               "api/repos/#{repository.name}/packages/#{meta.name}/releases/1.0.0"

      assert get_resp_header(conn, "cache-control") == ["private, max-age=60"]
      package = Hexpm.Repo.get_by!(Package, name: meta.name)
      assert package.repository_id == repository.id
    end

    test "new package as organization", %{organization: organization, repository: repository} do
      meta = %{
        name: Fake.sequence(:package),
        version: "1.0.0",
        description: "Domain-specific language."
      }

      result =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(organization))
        |> post("/api/repos/#{repository.name}/publish", create_tar(meta))
        |> json_response(201)

      assert result["url"] =~
               "api/repos/#{repository.name}/packages/#{meta.name}/releases/1.0.0"

      package = Hexpm.Repo.get_by!(Package, name: meta.name)
      assert package.repository_id == repository.id
    end

    test "existing package", %{user: user, repository: repository} do
      package =
        insert(
          :package,
          repository_id: repository.id,
          package_owners: [build(:package_owner, user: user)]
        )

      insert(:organization_user, organization: repository.organization, user: user)

      meta = %{name: package.name, version: "1.0.0", description: "Domain-specific language."}

      result =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/repos/#{repository.name}/publish", create_tar(meta))
        |> json_response(201)

      assert result["url"] =~
               "api/repos/#{repository.name}/packages/#{meta.name}/releases/1.0.0"

      package = Hexpm.Repo.get_by!(Package, name: meta.name)
      assert package.repository_id == repository.id
    end

    test "existing package as organization", %{organization: organization, repository: repository} do
      package = insert(:package, repository_id: repository.id)

      meta = %{name: package.name, version: "1.0.0", description: "Domain-specific language."}

      result =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(organization))
        |> post("/api/repos/#{repository.name}/publish", create_tar(meta))
        |> json_response(201)

      assert result["url"] =~
               "api/repos/#{repository.name}/packages/#{meta.name}/releases/1.0.0"

      package = Hexpm.Repo.get_by!(Package, name: meta.name)
      assert package.repository_id == repository.id
    end

    test "can update private package after grace period", %{
      user: user,
      repository: repository
    } do
      package =
        insert(
          :package,
          package_owners: [build(:package_owner, user: user)],
          repository_id: repository.id
        )

      insert(
        :release,
        package: package,
        version: "0.0.1",
        inserted_at: %{DateTime.utc_now() | year: 2000}
      )

      insert(:organization_user, organization: repository.organization, user: user)

      meta = %{name: package.name, version: "0.0.1", description: "description"}

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/repos/#{repository.name}/publish?replace=true", create_tar(meta))
      |> json_response(200)
    end

    test "cannot update release after grace period even when given replace flag", %{
      user: user,
      package: package,
      release: release
    } do
      Ecto.Changeset.change(package, inserted_at: %{DateTime.utc_now() | year: 2000})
      |> Hexpm.Repo.update!()

      Ecto.Changeset.change(release, inserted_at: %{DateTime.utc_now() | year: 2000})
      |> Hexpm.Repo.update!()

      meta = %{name: package.name, version: "0.0.1", description: "description"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/publish?replace=true", create_tar(meta))

      result = json_response(conn, 422)

      assert result["errors"]["inserted_at"] ==
               "can only modify a release up to one hour after publication"
    end

    test "default to replace private package after grace period if replace param is not set",
         %{
           user: user,
           repository: repository
         } do
      package =
        insert(
          :package,
          package_owners: [build(:package_owner, user: user)],
          repository_id: repository.id
        )

      insert(
        :release,
        package: package,
        version: "0.0.1",
        inserted_at: %{DateTime.utc_now() | year: 2000}
      )

      insert(:organization_user, organization: repository.organization, user: user)

      meta = %{name: package.name, version: "0.0.1", description: "description"}

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/repos/#{repository.name}/publish", create_tar(meta))
      |> json_response(200)
    end

    test "cannot update private package after grace period if replace param is set to false",
         %{
           user: user,
           repository: repository
         } do
      package =
        insert(
          :package,
          package_owners: [build(:package_owner, user: user)],
          repository_id: repository.id
        )

      insert(
        :release,
        package: package,
        version: "0.0.1",
        inserted_at: %{DateTime.utc_now() | year: 2000}
      )

      insert(:organization_user, organization: repository.organization, user: user)

      meta = %{name: package.name, version: "0.0.1", description: "description"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key_for(user))
        |> post("/api/repos/#{repository.name}/publish?replace=false", create_tar(meta))

      result = json_response(conn, 422)

      assert result["errors"]["inserted_at"] ==
               "must include the --replace flag to update an existing release"
    end

    test "non existent repository", %{user: user} do
      meta = %{
        name: Fake.sequence(:package),
        version: "1.0.0",
        description: "Domain-specific language."
      }

      build_conn()
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", key_for(user))
      |> post("/api/repos/DOES_NOT_EXIST/publish", create_tar(meta))
      |> json_response(404)
    end
  end

  describe "DELETE /api/packages/:name/releases/:version" do
    test "an organization key exchanged for a token publishes a new package and reverts it",
         %{organization: organization} do
      key = insert(:key, organization: organization, user: nil)

      client =
        insert(:oauth_client,
          allowed_grant_types: ["client_credentials"],
          allowed_scopes: ["api:write"]
        )

      token =
        build_conn()
        |> post("/api/oauth/token", %{
          grant_type: "client_credentials",
          client_id: client.client_id,
          client_secret: key.user_secret,
          scope: "api:write"
        })
        |> json_response(200)
        |> Map.fetch!("access_token")

      name = Fake.sequence(:package)

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", "Bearer #{token}")

      conn
      |> post(
        "/api/packages/#{name}/releases",
        create_tar(%{name: name, version: "1.0.0", description: "Org release"})
      )
      |> json_response(201)

      package = Repo.get_by!(Package, name: name)

      assert Repo.get_by!(Hexpm.Repository.PackageOwner, package_id: package.id).user_id ==
               Repo.preload(organization, :user).user.id

      assert conn |> delete("/api/packages/#{name}/releases/1.0.0") |> response(204)
      refute Repo.get_by(Package, name: name)
    end

    test "delete release validates release age", %{user: user, package: package, release: release} do
      Ecto.Changeset.change(package, inserted_at: %{DateTime.utc_now() | year: 2000})
      |> Hexpm.Repo.update!()

      Ecto.Changeset.change(release, inserted_at: %{DateTime.utc_now() | year: 2000})
      |> Hexpm.Repo.update!()

      conn =
        build_conn()
        |> put_req_header("authorization", key_for(user))
        |> delete("/api/packages/#{package.name}/releases/0.0.1")

      result = json_response(conn, 422)

      assert result["errors"]["inserted_at"] ==
               "can only delete a release up to one hour after publication"
    end

    test "delete package validates dependants", %{user: user, package: package} do
      package2 = insert(:package)
      release2 = insert(:release, package: package2, version: "0.0.1")
      insert(:requirement, release: release2, dependency: package, requirement: "~> 0.0.1")

      result =
        build_conn()
        |> put_req_header("authorization", key_for(user))
        |> delete("/api/packages/#{package.name}/releases/0.0.1")
        |> json_response(422)

      assert result["errors"]["name"] ==
               "you cannot delete this package because other packages depend on it"
    end

    test "delete release", %{user: user, package: package, release: release} do
      Ecto.Changeset.change(release, inserted_at: DateTime.add(DateTime.utc_now(), 60, :second))
      |> Hexpm.Repo.update!()

      RegistryBuilder.full(Repository.hexpm())

      build_conn()
      |> put_req_header("authorization", key_for(user))
      |> delete("/api/packages/#{package.name}/releases/0.0.1")
      |> response(204)

      refute Hexpm.Repo.get_by(Package, name: package.name)
      refute Hexpm.Repo.get_by(assoc(package, :releases), version: "0.0.1")

      Oban.drain_queue(queue: :registry)

      refute Hexpm.Store.get(:repo_bucket, "packages/#{package.name}", [])

      [log] = Hexpm.Repo.all(AuditLog)
      assert log.user_id == user.id
      assert log.action == "release.revert"
      assert log.params["package"]["name"] == package.name
      assert log.params["release"]["version"] == "0.0.1"
    end

    test "delete non-last package release", %{user: user, package: package, release: release} do
      Ecto.Changeset.change(release, inserted_at: DateTime.add(DateTime.utc_now(), 60, :second))
      |> Hexpm.Repo.update!()

      insert(:release, package: package)

      RegistryBuilder.full(Repository.hexpm())

      build_conn()
      |> put_req_header("authorization", key_for(user))
      |> delete("/api/packages/#{package.name}/releases/0.0.1")
      |> response(204)

      assert Hexpm.Repo.get_by(Package, name: package.name)
      refute Hexpm.Repo.get_by(assoc(package, :releases), version: "0.0.1")

      Oban.drain_queue(queue: :registry)

      assert Hexpm.Store.get(:repo_bucket, "packages/#{package.name}", [])
    end
  end

  describe "DELETE /api/repos/:repository/packages/:name/releases/:version" do
    test "authorizes", %{user: user, repository: repository} do
      package =
        insert(
          :package,
          repository_id: repository.id,
          package_owners: [build(:package_owner, user: user)]
        )

      insert(:release, package: package, version: "0.0.1")

      build_conn()
      |> put_req_header("authorization", key_for(user))
      |> delete("/api/repos/#{repository.name}/packages/#{package.name}/releases/0.0.1")
      |> response(404)

      assert Hexpm.Repo.get_by(Package, name: package.name)
      assert Hexpm.Repo.get_by(assoc(package, :releases), version: "0.0.1")
    end

    test "a read-only key gets the same answer whether the release exists or not", %{
      user: user,
      repository: repository
    } do
      package = insert(:package, repository_id: repository.id)
      insert(:release, package: package, version: "0.0.1")
      key = key_for(user, [%{domain: "api", resource: "read"}])
      base = "/api/repos/#{repository.name}/packages"

      paths = [
        "#{base}/#{package.name}/releases/0.0.1",
        "#{base}/#{package.name}/releases/0.0.2",
        "#{base}/no_such_package/releases/0.0.1"
      ]

      responses =
        for path <- paths do
          conn =
            build_conn()
            |> put_req_header("authorization", key)
            |> delete(path)

          {conn.status, conn.resp_body}
        end

      assert [response, response, response] = responses

      assert Hexpm.Repo.get_by(assoc(package, :releases), version: "0.0.1")
    end

    test "organization needs to have active billing", %{user: user} do
      repository = insert(:repository, organization: build(:organization, billing_active: false))
      insert(:organization_user, organization: repository.organization, user: user, role: "write")

      package =
        insert(
          :package,
          repository_id: repository.id,
          package_owners: [build(:package_owner, user: user)]
        )

      insert(:release, package: package, version: "0.0.1")

      build_conn()
      |> put_req_header("authorization", key_for(user))
      |> delete("/api/repos/#{repository.name}/packages/#{package.name}/releases/0.0.1")
      |> response(403)

      assert Hexpm.Repo.get_by(Package, name: package.name)
      assert Hexpm.Repo.get_by(assoc(package, :releases), version: "0.0.1")
    end

    test "delete release", %{user: user, repository: repository} do
      package =
        insert(
          :package,
          repository_id: repository.id,
          package_owners: [build(:package_owner, user: user)]
        )

      insert(:release, package: package, version: "0.0.1")
      insert(:organization_user, organization: repository.organization, user: user)

      build_conn()
      |> put_req_header("authorization", key_for(user))
      |> delete("/api/repos/#{repository.name}/packages/#{package.name}/releases/0.0.1")
      |> response(204)

      refute Hexpm.Repo.get_by(Package, name: package.name)
      refute Hexpm.Repo.get_by(assoc(package, :releases), version: "0.0.1")
    end

    test "can delete private package release after grace period", %{
      user: user,
      repository: repository
    } do
      package =
        insert(
          :package,
          repository_id: repository.id,
          package_owners: [build(:package_owner, user: user)]
        )

      insert(
        :release,
        package: package,
        version: "0.0.1",
        inserted_at: %{DateTime.utc_now() | year: 2000}
      )

      insert(:organization_user, organization: repository.organization, user: user)

      build_conn()
      |> put_req_header("authorization", key_for(user))
      |> delete("/api/repos/#{repository.name}/packages/#{package.name}/releases/0.0.1")
      |> response(204)
    end
  end

  describe "GET /api/packages/:name/releases/:version" do
    test "get release", %{package: package, release: release} do
      conn = get(build_conn(), "/api/packages/#{package.name}/releases/#{release.version}")
      result = json_response(conn, 200)
      assert get_resp_header(conn, "cache-control") == ["public, max-age=60"]

      assert result["configs"]["mix.exs"] == ~s({:#{package.name}, "~> 0.0.1"})

      assert result["url"] ==
               "http://localhost:5000/api/packages/#{package.name}/releases/#{release.version}"

      assert result["html_url"] ==
               "http://localhost:5000/packages/#{package.name}/#{release.version}"

      assert result["docs_html_url"] ==
               "http://#{String.replace(package.name, "_", "-")}.localhost:5002/#{release.version}/"

      assert result["version"] == "#{release.version}"

      assert result["security_advisories"] == []
    end

    test "get unknown release", %{package: package} do
      conn = get(build_conn(), "/api/packages/#{package.name}/releases/1.2.3")
      assert conn.status == 404

      conn = get(build_conn(), "/api/packages/unknown/releases/1.2.3")
      assert conn.status == 404
    end

    test "get release with invalid version", %{package: package} do
      conn = get(build_conn(), "/api/packages/#{package.name}/releases/v1.2.3")
      assert json_response(conn, 400)["message"] == "invalid version: v1.2.3"
    end

    test "get release with requirements", %{package: package, release: release} do
      package2 = insert(:package)
      insert(:release, package: package2, version: "0.0.1")
      insert(:requirement, release: release, dependency: package2, requirement: "~> 0.0.1")

      result =
        build_conn()
        |> get("/api/packages/#{package.name}/releases/#{release.version}")
        |> json_response(200)

      assert result["url"] =~ "/api/packages/#{package.name}/releases/#{release.version}"
      assert result["html_url"] =~ "/packages/#{package.name}/#{release.version}"
      assert result["version"] == "#{release.version}"
      assert result["requirements"][package2.name]["requirement"] == "~> 0.0.1"
    end

    test "get release with security advisories", %{package: package, release: release} do
      result =
        build_conn()
        |> get("/api/packages/#{package.name}/releases/#{release.version}")
        |> json_response(200)

      assert result["version"] == "#{release.version}"
      assert result["security_advisories"] == []

      record = %{
        id: "GHSA-test-1234-abcd",
        summary: "Test security vulnerability",
        aliases: [],
        published_at: ~U[2024-04-03 16:46:30Z],
        modified_at: ~U[2024-04-05 01:28:39Z],
        withdrawn_at: nil,
        cvss_vector: nil,
        cvss_score: nil,
        cvss_rating: nil,
        references: [],
        affected: [
          %{package: package.name, requirements: [], versions: ["0.0.1"]}
        ]
      }

      Hexpm.Security.Advisories.upsert([record], %{package.name => package.id})

      result =
        build_conn()
        |> get("/api/packages/#{package.name}/releases/#{release.version}")
        |> json_response(200)

      assert result["url"] =~ "/api/packages/#{package.name}/releases/#{release.version}"
      assert result["html_url"] =~ "/packages/#{package.name}/#{release.version}"
      assert result["version"] == "#{release.version}"
      assert length(result["security_advisories"]) == 1
      assert hd(result["security_advisories"])["id"] == "GHSA-test-1234-abcd"
      assert hd(result["security_advisories"])["summary"] == "Test security vulnerability"
    end
  end

  describe "GET /api/repos/:repository/packages/:name/releases/:version" do
    test "get release authorizes", %{user: user, repository: repository} do
      package = insert(:package, repository_id: repository.id)
      insert(:release, package: package, version: "0.0.1")

      build_conn()
      |> put_req_header("authorization", key_for(user))
      |> get("/api/repos/#{repository.name}/packages/#{package.name}/releases/0.0.1")
      |> json_response(404)
    end

    test "get release returns 404 for non-existent repository", %{user: user} do
      package = insert(:package)
      insert(:release, package: package, version: "0.0.1")

      build_conn()
      |> put_req_header("authorization", key_for(user))
      |> get("/api/repos/NONEXISTANT_REPOSITORY/packages/#{package.name}/releases/0.0.1")
      |> json_response(404)
    end

    test "get release", %{user: user, repository: repository} do
      package = insert(:package, repository_id: repository.id)
      insert(:release, package: package, version: "0.0.1", has_docs: true)
      insert(:organization_user, organization: repository.organization, user: user)

      conn =
        build_conn()
        |> put_req_header("authorization", key_for(user))
        |> get("/api/repos/#{repository.name}/packages/#{package.name}/releases/0.0.1")

      result = json_response(conn, 200)
      assert get_resp_header(conn, "cache-control") == ["private, max-age=60"]

      assert result["url"] ==
               "http://localhost:5000/api/repos/#{repository.name}/packages/#{package.name}/releases/0.0.1"

      assert result["html_url"] ==
               "http://localhost:5000/packages/#{repository.name}/#{package.name}/0.0.1"

      assert result["docs_html_url"] ==
               "http://#{String.replace(repository.name, "_", "-")}.localhost:5002/#{package.name}/0.0.1/"

      assert result["version"] == "0.0.1"
    end
  end

  describe "GET /api/packages/:name/releases/:version/downloads" do
    setup do
      user = insert(:user)
      package = insert(:package, package_owners: [build(:package_owner, user: user)])
      relprev = insert(:release, package: package, version: "0.0.1")
      release = insert(:release, package: package, version: "0.0.2")

      insert(:download, package: package, release: relprev, downloads: 8, day: ~D[2000-01-01])
      insert(:download, package: package, release: release, downloads: 1, day: ~D[2000-01-01])
      insert(:download, package: package, release: release, downloads: 3, day: ~D[2000-02-01])
      insert(:download, package: package, release: release, downloads: 2, day: ~D[2000-02-07])
      insert(:download, package: package, release: release, downloads: 4, day: ~D[2000-02-08])

      Hexpm.Repo.refresh_view(Hexpm.Repository.ReleaseDownloadBreakdown)

      %{
        user: user,
        package: package,
        release: release
      }
    end

    test "get release downloads (all by default)", %{package: package, release: release} do
      result =
        build_conn()
        |> get("/api/packages/#{package.name}/releases/#{release.version}")
        |> json_response(200)

      assert result["version"] == "#{release.version}"
      assert result["downloads"] == 10

      result =
        build_conn()
        |> get("/api/packages/#{package.name}/releases/#{release.version}?downloads=all")
        |> json_response(200)

      assert result["version"] == "#{release.version}"
      assert result["downloads"] == 10

      result =
        build_conn()
        |> get("/api/packages/#{package.name}/releases/#{release.version}?downloads=xxx")
        |> json_response(200)

      assert result["version"] == "#{release.version}"
      assert result["downloads"] == 10
    end

    test "get release downloads by day", %{package: package, release: release} do
      result =
        build_conn()
        |> get("/api/packages/#{package.name}/releases/#{release.version}?downloads=day")
        |> json_response(200)

      assert result["version"] == "#{release.version}"

      assert result["downloads"] == [
               ["2000-01-01", 1],
               ["2000-02-01", 3],
               ["2000-02-07", 2],
               ["2000-02-08", 4]
             ]
    end

    test "get release downloads by month", %{package: package, release: release} do
      result =
        build_conn()
        |> get("/api/packages/#{package.name}/releases/#{release.version}?downloads=month")
        |> json_response(200)

      assert result["version"] == "#{release.version}"

      assert result["downloads"] == [
               ["2000-01", 1],
               ["2000-02", 9]
             ]
    end

    test "get release downloads limited to range", %{package: package, release: release} do
      result =
        build_conn()
        |> get(
          "/api/packages/#{package.name}/releases/#{release.version}?" <>
            "downloads=day&downloads_after=2000-01-02&downloads_before=2000-02-07"
        )
        |> json_response(200)

      assert result["version"] == "#{release.version}"

      assert result["downloads"] == [
               ["2000-02-01", 3],
               ["2000-02-07", 2]
             ]
    end

    test "get release downloads (all) limited to range", %{package: package, release: release} do
      result =
        build_conn()
        |> get(
          "/api/packages/#{package.name}/releases/#{release.version}?downloads_after=2000-02-01"
        )
        |> json_response(200)

      assert result["version"] == "#{release.version}"
      assert result["downloads"] == 9

      result =
        build_conn()
        |> get(
          "/api/packages/#{package.name}/releases/#{release.version}?" <>
            "downloads=all&downloads_after=2000-02-01&downloads_before=2000-02-07"
        )
        |> json_response(200)

      assert result["version"] == "#{release.version}"
      assert result["downloads"] == 5
    end
  end

  describe "TOTP validation for write operations with OAuth tokens" do
    setup %{user: user, package: package} do
      # Create OAuth client and session
      client = insert(:oauth_client)
      oauth_session = insert(:oauth_session, user: user, client_id: client.client_id)

      # Create OAuth token with write scope
      {:ok, oauth_token} =
        Hexpm.OAuth.Tokens.create_and_insert_for_user(
          user,
          client.client_id,
          ["api:write"],
          "authorization_code",
          "test_grant_ref",
          user_session_id: oauth_session.id
        )

      # Enable 2FA for user
      user_with_tfa =
        user
        |> Ecto.Changeset.change()
        |> Ecto.Changeset.put_embed(:tfa, %Hexpm.Accounts.TFA{
          apps: [
            %Hexpm.Accounts.TFAApp{
              name: "Authenticator app",
              secret: Hexpm.Accounts.TFA.generate_secret()
            }
          ]
        })
        |> Hexpm.Repo.update!()

      meta = %{
        name: package.name,
        version: "2.0.0",
        description: "New version with TOTP"
      }

      %{
        oauth_token: oauth_token,
        user_with_tfa: user_with_tfa,
        meta: meta,
        client: client,
        oauth_session: oauth_session
      }
    end

    test "write operation succeeds with valid TOTP code", %{
      oauth_token: oauth_token,
      user_with_tfa: user,
      meta: meta
    } do
      totp_code = Hexpm.Accounts.TFA.time_based_token(hd(user.tfa.apps).secret)

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", "Bearer #{oauth_token.access_token}")
        |> put_req_header("x-hex-otp", totp_code)
        |> post("/api/packages/#{meta.name}/releases", create_tar(meta))

      result = json_response(conn, 201)
      assert result["version"] == "2.0.0"
    end

    test "write operation fails without TOTP header", %{
      oauth_token: oauth_token,
      meta: meta
    } do
      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", "Bearer #{oauth_token.access_token}")
        |> post("/api/packages/#{meta.name}/releases", create_tar(meta))

      result = json_response(conn, 401)

      assert result["message"] ==
               "Two-factor authentication required. Include X-Hex-OTP header with your TOTP code."

      assert get_resp_header(conn, "www-authenticate") == [
               ~s(Bearer realm="hex", error="totp_required")
             ]
    end

    test "write operation fails with invalid TOTP code", %{
      oauth_token: oauth_token,
      meta: meta
    } do
      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", "Bearer #{oauth_token.access_token}")
        |> put_req_header("x-hex-otp", "000000")
        |> post("/api/packages/#{meta.name}/releases", create_tar(meta))

      result = json_response(conn, 401)
      assert result["message"] == "Invalid two-factor authentication code"

      assert get_resp_header(conn, "www-authenticate") == [
               ~s(Bearer realm="hex", error="invalid_totp")
             ]

      user_id = oauth_token.user_id

      assert_received {Hexpm.LogLines, :warning,
                       %{method: "totp", reason: "invalid_code", user_id: ^user_id}}
    end

    test "a valid TOTP code is refused once invalid codes are rate limited", %{
      oauth_token: oauth_token,
      user_with_tfa: user,
      meta: meta
    } do
      publish = fn code ->
        build_conn()
        |> Map.put(:remote_ip, {10, 0, 16, 2})
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", "Bearer #{oauth_token.access_token}")
        |> put_req_header("x-hex-otp", code)
        |> post("/api/packages/#{meta.name}/releases", create_tar(meta))
      end

      align_to_throttle_bucket(10 * 60_000)

      for _ <- 1..5, do: json_response(publish.("000000"), 401)
      json_response(publish.("000000"), 429)

      conn = publish.(Hexpm.Accounts.TFA.time_based_token(hd(user.tfa.apps).secret))

      assert json_response(conn, 429)["message"] =~
               "Too many failed two-factor authentication attempts"
    end

    test "read operation works without TOTP even with write-scoped token", %{
      oauth_token: oauth_token,
      package: package,
      release: release
    } do
      # Read operations should not require TOTP
      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{oauth_token.access_token}")
        |> get("/api/packages/#{package.name}/releases/#{release.version}")

      result = json_response(conn, 200)
      assert result["version"] == "#{release.version}"
    end

    test "write operation with read-only token doesn't require TOTP", %{
      user: user,
      package: package,
      client: client,
      oauth_session: oauth_session
    } do
      # Create token with only read scope
      {:ok, read_token} =
        Hexpm.OAuth.Tokens.create_and_insert_for_user(
          user,
          client.client_id,
          ["api:read"],
          "authorization_code",
          "test_grant_ref",
          user_session_id: oauth_session.id
        )

      meta = %{name: package.name, version: "3.0.0", description: "Test"}

      # Should fail due to insufficient permissions, not TOTP
      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", "Bearer #{read_token.access_token}")
        |> post("/api/packages/#{meta.name}/releases", create_tar(meta))

      result = json_response(conn, 403)
      # Should fail with domain error, not TOTP error
      assert result["message"] == "insufficient scope for this action"

      assert get_resp_header(conn, "www-authenticate") == [
               ~s(Bearer realm="hex", error="insufficient_scope")
             ]
    end

    test "write operation with API key (not OAuth) doesn't require TOTP", %{
      user: user,
      package: package
    } do
      # Enable 2FA on user
      user_with_tfa =
        user
        |> Ecto.Changeset.change()
        |> Ecto.Changeset.put_embed(:tfa, %Hexpm.Accounts.TFA{
          apps: [
            %Hexpm.Accounts.TFAApp{
              name: "Authenticator app",
              secret: Hexpm.Accounts.TFA.generate_secret()
            }
          ]
        })
        |> Hexpm.Repo.update!()

      # Create API key
      key = insert(:key, user: user_with_tfa)
      meta = %{name: package.name, version: "4.0.0", description: "Test"}

      # API keys don't require TOTP (only OAuth tokens do)
      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", key.user_secret)
        |> post("/api/packages/#{meta.name}/releases", create_tar(meta))

      result = json_response(conn, 201)
      assert result["version"] == "4.0.0"
    end

    test "user without 2FA enabled is blocked from write operations", %{
      package: package,
      client: client
    } do
      # Create a new user without 2FA
      user_no_tfa = insert(:user)
      insert(:package_owner, package: package, user: user_no_tfa)

      # Create session and token for this user
      oauth_session_no_tfa =
        insert(:oauth_session, user: user_no_tfa, client_id: client.client_id)

      {:ok, token_no_tfa} =
        Hexpm.OAuth.Tokens.create_and_insert_for_user(
          user_no_tfa,
          client.client_id,
          ["api:write"],
          "authorization_code",
          "test_grant_ref",
          user_session_id: oauth_session_no_tfa.id
        )

      meta = %{name: package.name, version: "5.0.0", description: "Test"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/octet-stream")
        |> put_req_header("authorization", "Bearer #{token_no_tfa.access_token}")
        |> post("/api/packages/#{meta.name}/releases", create_tar(meta))

      result = json_response(conn, 403)
      assert result["message"] == "Two-factor authentication must be enabled for API write access"
    end
  end

  defp create_tar_with_symlink(meta, archive_name, target) do
    tmp_dir = Hexpm.TmpDir.tmp_dir("release-controller-test")
    link_path = Path.join(tmp_dir, "link")

    try do
      File.ln_s!(target, link_path)
      files = if archive_name == "README.md", do: [], else: [{"README.md", "README"}]
      create_tar(meta, files ++ [{archive_name, String.to_charlist(link_path)}])
    after
      Hexpm.TmpDir.cleanup()
    end
  end

  defp assert_unsafe_path(tarball) do
    tmp_dir = Hexpm.TmpDir.tmp_dir("release-controller-test")

    try do
      assert {:error, {:inner_tarball, {~c"../outside", :unsafe_path}}} =
               :hex_tarball.unpack(tarball, String.to_charlist(tmp_dir))
    after
      Hexpm.TmpDir.cleanup()
    end
  end

  defp publish_as(conn, user_or_organization, path, meta) do
    conn
    |> put_req_header("content-type", "application/octet-stream")
    |> put_req_header("authorization", key_for(user_or_organization))
    |> post(path, create_tar(meta))
  end
end
