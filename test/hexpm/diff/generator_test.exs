defmodule Hexpm.Diff.GeneratorTest do
  use Hexpm.DataCase, async: false
  use Oban.Testing, repo: Hexpm.RepoBase

  import Hexpm.DiffHelpers

  alias Hexpm.Diff.{Cache, Generator, Worker}

  test "generates stored diffs from verified tarballs with all supported file cases" do
    package = insert(:package, name: "generator_cases")

    insert_tarball_release(package, "1.0.0", %{
      "changed.ex" => "old = 1\n",
      "removed.txt" => "removed\n",
      "invalid.bin" => <<"old", 0xFF, "\n">>,
      "mode.sh" => {"echo same\n", 0o644},
      "huge.bin" => String.duplicate("a", 200_001)
    })

    insert_tarball_release(package, "2.0.0", %{
      "changed.ex" => "new = 2\n",
      "added.txt" => "added\n",
      "invalid.bin" => <<"new", 0xFE, "\n">>,
      "mode.sh" => {"echo same\n", 0o755},
      "huge.bin" => String.duplicate("b", 200_001)
    })

    {:ok, request} = Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0", [])
    assert :ok = Generator.generate(request)

    assert {:ok, metadata, pieces} = Hexpm.Diff.fetch(request)
    assert metadata.files_changed == 7
    assert metadata.total_diffs == 7
    assert metadata.total_additions >= 3
    assert metadata.total_deletions >= 3

    assert metadata.files == [
             "added.txt",
             "changed.ex",
             "hex_metadata.config",
             "huge.bin",
             "invalid.bin",
             "mode.sh",
             "removed.txt"
           ]

    assert Enum.map(pieces, &Hexpm.Diff.piece_file/1) == metadata.files

    loaded = Enum.map(pieces, &Hexpm.Diff.fetch_piece/1)
    assert Enum.any?(loaded, &match?({:ok, {:too_large, "huge.bin"}}, &1))

    raw_diffs = for {:ok, {:diff, diff, _, _}} <- loaded, do: diff
    assert Enum.any?(raw_diffs, &String.contains?(&1, "new file mode"))
    assert Enum.any?(raw_diffs, &String.contains?(&1, "deleted file mode"))
    assert Enum.any?(raw_diffs, &String.contains?(&1, "old mode"))
    assert Enum.any?(raw_diffs, &String.contains?(&1, "new mode"))
    assert Enum.all?(raw_diffs, &String.valid?/1)
    assert Enum.any?(raw_diffs, &String.contains?(&1, "?"))

    for {:ok, {:diff, diff, from_path, to_path}} <- loaded do
      assert {:ok, [_patch]} =
               GitDiff.parse_patch(diff, relative_from: from_path, relative_to: to_path)
    end

    assert :ok = Generator.generate(request)
    assert {:ok, ^metadata, repeated_pieces} = Hexpm.Diff.fetch(request)
    assert Enum.map(repeated_pieces, & &1.key) == Enum.map(pieces, & &1.key)
  end

  describe "whole-tree diff" do
    setup do
      package = insert(:package, name: "generator_whole_tree")
      same = Enum.map_join(1..40, "", &"line #{&1}\n")

      from_files = %{
        "lib/changed.ex" => "defmodule A do\n  def a, do: 1\nend\n",
        "lib/renamed_from.ex" => same,
        "lib/deleted.ex" => "deleted\n",
        "lib/space.ex" => "value = 1\n",
        "lib/unchanged.ex" => "unchanged\n",
        "image.bin" => <<0, 1, 2, 3, 255, 0>>,
        "huge.txt" => String.duplicate("a", 100_001),
        "mode.sh" => {"echo\n", 0o644},
        "conflict" => "file becomes a directory\n",
        "dir/a.ex" => "dir a\n",
        "dir.ex" => "dir.ex\n",
        "with space.ex" => "old\n",
        "weird b/name b.ex" => "old\n",
        "tab\tname.ex" => "old\n",
        "new\nline.ex" => "old\n",
        "quo\"te.ex" => "old\n",
        "back\\slash.ex" => "old\n",
        "control\x01.ex" => "old\n",
        "é.ex" => "old\n"
      }

      to_files = %{
        "lib/changed.ex" => "defmodule A do\n  def a, do: 2\nend\n",
        "lib/renamed_to.ex" => same,
        "lib/added.ex" => "added\n",
        "lib/empty.ex" => "",
        "lib/space.ex" => "value    =    1\n",
        "lib/unchanged.ex" => "unchanged\n",
        "image.bin" => <<0, 1, 2, 4, 255, 0>>,
        "huge.txt" => String.duplicate("b", 100_001),
        "mode.sh" => {"echo\n", 0o755},
        "conflict/inner.ex" => "directory now\n",
        "dir/a.ex" => "dir a changed\n",
        "dir.ex" => "dir.ex changed\n",
        "with space.ex" => "new\n",
        "weird b/name b.ex" => "new\n",
        "tab\tname.ex" => "new\n",
        "new\nline.ex" => "new\n",
        "quo\"te.ex" => "new\n",
        "back\\slash.ex" => "new\n",
        "control\x01.ex" => "new\n",
        "é.ex" => "new\n"
      }

      insert_tarball_release(package, "1.0.0", from_files,
        symlinks: %{"link.ex" => "lib/changed.ex"}
      )

      insert_tarball_release(package, "2.0.0", to_files)

      files =
        (Map.keys(from_files) ++ Map.keys(to_files) ++ ["hex_metadata.config"])
        |> Enum.uniq()
        |> Enum.sort()

      {:ok, package: package, files: files}
    end

    for ignore_whitespace <- [false, true] do
      test "matches a per-file git diff with ignore_whitespace: #{ignore_whitespace}", %{
        package: package,
        files: files
      } do
        ignore_whitespace = unquote(ignore_whitespace)

        {:ok, request} =
          Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0",
            ignore_whitespace: ignore_whitespace
          )

        assert :ok = Generator.generate(request)
        assert {:ok, metadata, pieces} = Hexpm.Diff.fetch(request)
        loaded = Enum.map(pieces, &Hexpm.Diff.fetch_piece/1)
        [{from_dir, to_dir} | _] = for {:ok, {:diff, _, from, to}} <- loaded, do: {from, to}

        expected =
          Enum.flat_map(files, fn file ->
            from_path = Path.join(from_dir, file)
            to_path = Path.join(to_dir, file)
            from_path = if File.regular?(from_path), do: from_path, else: "/dev/null"
            to_path = if File.regular?(to_path), do: to_path, else: "/dev/null"

            cond do
              file == "huge.txt" ->
                [{sanitize(file), {:ok, {:too_large, sanitize(file)}}}]

              diff = per_file_git_diff(from_path, to_path, ignore_whitespace) ->
                [{sanitize(file), {:ok, {:diff, sanitize(diff), from_dir, to_dir}}}]

              true ->
                []
            end
          end)

        assert Enum.zip(metadata.files, loaded) == expected

        refute "lib/unchanged.ex" in metadata.files
        refute "link.ex" in metadata.files
        assert "lib/renamed_from.ex" in metadata.files
        assert "lib/renamed_to.ex" in metadata.files
        assert "conflict" in metadata.files
        assert "conflict/inner.ex" in metadata.files
        assert "lib/empty.ex" in metadata.files
        assert "mode.sh" in metadata.files
        assert "lib/space.ex" in metadata.files == not ignore_whitespace
      end
    end
  end

  test "symlinks in tarballs are skipped and link cycles do not multiply the tree" do
    package = insert(:package, name: "generator_symlinks")

    insert_tarball_release(
      package,
      "1.0.0",
      %{"lib/a.ex" => "old = 1\n", "sub/real.txt" => "content\n"},
      symlinks: %{"sub/loop" => "..", "link.ex" => "lib/a.ex"}
    )

    insert_tarball_release(package, "2.0.0", %{
      "lib/a.ex" => "new = 2\n",
      "sub/real.txt" => "content\n"
    })

    tarball = Hexpm.Store.get(:repo_bucket, "tarballs/#{package.name}-1.0.0.tar")
    unpack_dir = Hexpm.TmpDir.tmp_dir("generator-symlinks")
    {:ok, _} = :hex_tarball.unpack(tarball, to_charlist(unpack_dir))
    assert File.lstat!(Path.join(unpack_dir, "sub/loop")).type == :symlink
    assert File.lstat!(Path.join(unpack_dir, "link.ex")).type == :symlink

    {:ok, request} = Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0", [])
    assert :ok = Generator.generate(request)

    assert {:ok, metadata, [_piece]} = Hexpm.Diff.fetch(request)
    assert metadata.total_diffs == 1
    assert metadata.files == ["lib/a.ex"]
  end

  test "generates diffs for private repository releases from namespaced tarballs" do
    repository = insert(:repository)
    package = insert(:package, repository_id: repository.id, name: "generator_private")

    insert_tarball_release(package, "1.0.0", %{"lib.ex" => "old = 1\n"},
      repository: repository.name
    )

    insert_tarball_release(package, "2.0.0", %{"lib.ex" => "new = 2\n"},
      repository: repository.name
    )

    {:ok, request} = Hexpm.Diff.prepare(repository.name, package.name, "1.0.0", "2.0.0", [])
    assert :ok = perform_job(Worker, Hexpm.Diff.Request.to_args(request))

    assert {:ok, metadata, pieces} = Hexpm.Diff.fetch(request)
    assert metadata.files == ["lib.ex"]

    assert Enum.all?(pieces, fn piece ->
             String.starts_with?(piece.key, "repos/#{repository.name}/diffs/")
           end)
  end

  test "whitespace mode has a distinct cache and suppresses whitespace-only changes" do
    package = insert(:package, name: "generator_whitespace")
    insert_tarball_release(package, "1.0.0", %{"space.ex" => "value = 1\n"})
    insert_tarball_release(package, "2.0.0", %{"space.ex" => "value    =    1\n"})

    {:ok, normal} = Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0", [])

    {:ok, ignored} =
      Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0", ignore_whitespace: true)

    assert :ok = Generator.generate(normal)
    assert {:ok, %{total_diffs: 1}, [_]} = Hexpm.Diff.fetch(normal)

    assert :ok = Generator.generate(ignored)
    assert {:ok, %{total_diffs: 0, files_changed: 0}, []} = Hexpm.Diff.fetch(ignored)
  end

  test "identical oversized files are unchanged" do
    package = insert(:package, name: "generator_identical_oversized")
    contents = String.duplicate("same", 1024 * 1024)
    insert_tarball_release(package, "1.0.0", %{"huge.bin" => contents})
    insert_tarball_release(package, "2.0.0", %{"huge.bin" => contents})

    {:ok, request} = Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0", [])
    assert :ok = Generator.generate(request)
    assert {:ok, %{total_diffs: 0, files_changed: 0}, []} = Hexpm.Diff.fetch(request)
  end

  test "mode changes retain nonstandard executable bits" do
    package = insert(:package, name: "generator_unreadable_mode")
    insert_tarball_release(package, "1.0.0", %{"script" => {"same\n", 0o511}})
    insert_tarball_release(package, "2.0.0", %{"script" => {"same\n", 0o644}})

    {:ok, request} = Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0", [])
    assert :ok = Generator.generate(request)
    assert {:ok, %{total_diffs: 1}, [piece]} = Hexpm.Diff.fetch(request)
    assert {:ok, {:diff, diff, _, _}} = Hexpm.Diff.fetch_piece(piece)
    assert diff =~ "old mode 100755"
    assert diff =~ "new mode 100644"
  end

  test "a .gitattributes in a release doesn't change the diff" do
    package = insert(:package, name: "generator_gitattributes")
    insert_tarball_release(package, "1.0.0", %{"lib.ex" => "old = 1\n"})

    insert_tarball_release(package, "2.0.0", %{
      "lib.ex" => "new = 2\n",
      ".gitattributes" => "* -diff\n"
    })

    {:ok, request} = Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0", [])
    assert :ok = Generator.generate(request)
    assert {:ok, _metadata, pieces} = Hexpm.Diff.fetch(request)

    piece = Enum.find(pieces, &(Hexpm.Diff.piece_file(&1) == "lib.ex"))
    assert {:ok, {:diff, diff, _, _}} = Hexpm.Diff.fetch_piece(piece)
    assert diff =~ "+new = 2"
  end

  describe "limits" do
    setup do
      package = insert(:package, name: "generator_limits")

      insert_tarball_release(package, "1.0.0", %{
        "a.txt" => "old a\n",
        "b.txt" => "old b\n",
        "c.txt" => "old c\n",
        "huge.bin" => String.duplicate("a", 200_001)
      })

      insert_tarball_release(package, "2.0.0", %{
        "a.txt" => "new a\n",
        "b.txt" => "new b\n",
        "c.txt" => "old c\n",
        "huge.bin" => String.duplicate("b", 200_001)
      })

      {:ok, request} = Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0", [])
      {:ok, request: request}
    end

    test "a diff at the changed-file limit is generated", %{request: request} do
      put_limit(:diff_max_changed_files, 3)

      assert :ok = Generator.generate(request)
      assert {:ok, metadata, [_, _, _]} = Hexpm.Diff.fetch(request)
      assert metadata.files == ["a.txt", "b.txt", "huge.bin"]
    end

    test "a diff over the changed-file limit stores too-large metadata and no pieces", %{
      request: request
    } do
      put_limit(:diff_max_changed_files, 2)

      assert :ok = Generator.generate(request)
      assert {:ok, %{too_large: true, files_changed: 3}, []} = Hexpm.Diff.fetch(request)
      refute cache_object(Cache.diff_key(request, request.hash, 0))
    end

    test "the changed-byte limit counts both sides of files under the size limit", %{
      request: request
    } do
      put_limit(:diff_max_changed_bytes, 24)
      assert :ok = Generator.generate(request)
      assert {:ok, %{total_diffs: 3}, [_, _, _]} = Hexpm.Diff.fetch(request)

      Hexpm.Store.Memory.delete("diff_bucket", Cache.metadata_key(request, request.hash))
      put_limit(:diff_max_changed_bytes, 23)
      assert :ok = Generator.generate(request)
      assert {:ok, %{too_large: true, files_changed: 3}, []} = Hexpm.Diff.fetch(request)
    end

    test "the worker completes a job over the limit instead of retrying it", %{
      request: request
    } do
      put_limit(:diff_max_changed_files, 2)

      assert :ok = perform_job(Worker, Hexpm.Diff.Request.to_args(request))
      assert {:ok, %{too_large: true}, []} = Hexpm.Diff.fetch(request)
    end

    test "the worker discards a job that times out", %{request: request} do
      put_limit(:diff_timeout, 100)
      original_bucket = Application.fetch_env!(:hexpm, :diff_bucket)
      Application.put_env(:hexpm, :diff_bucket, {Hexpm.Diff.TestStore, "diff_bucket"})
      Application.put_env(:hexpm, :diff_test_store_put, {"-diff-0.json", :hang})

      on_exit(fn ->
        Application.put_env(:hexpm, :diff_bucket, original_bucket)
        Application.delete_env(:hexpm, :diff_test_store_put)
      end)

      assert {:discard, :timeout} = perform_job(Worker, Hexpm.Diff.Request.to_args(request))
      assert :miss = Hexpm.Diff.fetch(request)
    end
  end

  test "checksum failures never write completion metadata" do
    package = insert(:package, name: "generator_checksum")
    insert_tarball_release(package, "1.0.0", %{"same" => "one"})
    insert_tarball_release(package, "2.0.0", %{"same" => "two"})

    {:ok, request} = Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0", [])
    request = %{request | from_checksum: <<0::256>>}

    assert {:error, :checksum_mismatch} = Generator.generate(request)
    assert :miss = Hexpm.Diff.fetch(request)
    refute cache_object(Cache.metadata_key(request, request.hash))
  end

  test "piece storage failure leaves no completion marker and retry overwrites partial pieces" do
    package = insert(:package, name: "generator_retry")
    insert_tarball_release(package, "1.0.0", %{"a.txt" => "old a", "b.txt" => "old b"})
    insert_tarball_release(package, "2.0.0", %{"a.txt" => "new a", "b.txt" => "new b"})
    {:ok, request} = Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0", [])

    original_bucket = Application.fetch_env!(:hexpm, :diff_bucket)
    Application.put_env(:hexpm, :diff_bucket, {Hexpm.Diff.TestStore, "diff_bucket"})

    on_exit(fn ->
      Application.put_env(:hexpm, :diff_bucket, original_bucket)
      Application.delete_env(:hexpm, :diff_test_store_put)
    end)

    Application.put_env(:hexpm, :diff_test_store_put, {"-diff-1.json", nil})
    assert {:error, {%RuntimeError{}, _stacktrace}} = Generator.generate(request)
    assert cache_object(Cache.diff_key(request, request.hash, 0))
    refute cache_object(Cache.metadata_key(request, request.hash))

    Hexpm.Store.Memory.put(
      "diff_bucket",
      Cache.diff_key(request, request.hash, 0),
      "partial",
      []
    )

    Application.delete_env(:hexpm, :diff_test_store_put)
    assert :ok = Generator.generate(request)
    refute cache_object(Cache.diff_key(request, request.hash, 0)) == "partial"
    assert {:ok, %{total_diffs: 2}, [_, _]} = Hexpm.Diff.fetch(request)
  end

  test "metadata storage failure leaves no completion marker" do
    package = insert(:package, name: "generator_metadata_failure")
    insert_tarball_release(package, "1.0.0", %{"a.txt" => "old"})
    insert_tarball_release(package, "2.0.0", %{"a.txt" => "new"})
    {:ok, request} = Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0", [])

    original_bucket = Application.fetch_env!(:hexpm, :diff_bucket)
    Application.put_env(:hexpm, :diff_bucket, {Hexpm.Diff.TestStore, "diff_bucket"})

    on_exit(fn ->
      Application.put_env(:hexpm, :diff_bucket, original_bucket)
      Application.delete_env(:hexpm, :diff_test_store_put)
    end)

    Application.put_env(
      :hexpm,
      :diff_test_store_put,
      {"metadata/", {:error, :unavailable}}
    )

    assert {:error, {%RuntimeError{}, _stacktrace}} = Generator.generate(request)
    assert :miss = Hexpm.Diff.fetch(request)
    assert cache_object(Cache.diff_key(request, request.hash, 0))
    refute cache_object(Cache.metadata_key(request, request.hash))
  end

  test "missing and invalid tarballs fail without writing metadata" do
    package = insert(:package, name: "generator_invalid_tarball")

    insert(:release,
      package: package,
      version: "1.0.0",
      outer_checksum: :crypto.hash(:sha256, "missing")
    )

    invalid = "not a tarball"

    insert(:release,
      package: package,
      version: "2.0.0",
      outer_checksum: :crypto.hash(:sha256, invalid)
    )

    Hexpm.Store.put(
      :repo_bucket,
      "tarballs/#{package.name}-2.0.0.tar",
      invalid,
      []
    )

    {:ok, request} = Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0", [])
    assert {:error, :tarball_not_found} = Generator.generate(request)

    assert {:discard, :tarball_not_found} =
             perform_job(Worker, Hexpm.Diff.Request.to_args(request))

    assert :miss = Hexpm.Diff.fetch(request)

    Hexpm.Store.put(
      :repo_bucket,
      "tarballs/#{package.name}-1.0.0.tar",
      invalid,
      []
    )

    request = %{
      request
      | from_checksum: :crypto.hash(:sha256, invalid),
        hash:
          Hexpm.Diff.Request.cache_hash(
            request.cache_version,
            :crypto.hash(:sha256, invalid),
            request.to_checksum,
            false
          )
    }

    assert {:error, {:invalid_tarball, _reason}} = Generator.generate(request)
    assert :miss = Hexpm.Diff.fetch(request)
  end

  test "queued jobs retain the cache version in their arguments across deploys" do
    package = insert(:package, name: "generator_cache_version")
    insert_tarball_release(package, "1.0.0", %{"a" => "old"})
    insert_tarball_release(package, "2.0.0", %{"a" => "new"})
    {:ok, request} = Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0", [])
    args = Hexpm.Diff.Request.to_args(request)

    original_cache_version = Application.fetch_env!(:hexpm, :diff_cache_version)
    Application.put_env(:hexpm, :diff_cache_version, original_cache_version + 1)
    on_exit(fn -> Application.put_env(:hexpm, :diff_cache_version, original_cache_version) end)

    assert :ok = perform_job(Worker, args)
    assert {:ok, %{total_diffs: 1}, [_piece]} = Hexpm.Diff.fetch(request)
  end

  test "worker executes generation directly and rejects malformed arguments" do
    package = insert(:package, name: "generator_worker")
    insert_tarball_release(package, "1.0.0", %{"a" => "old"})
    insert_tarball_release(package, "2.0.0", %{"a" => "new"})
    {:ok, request} = Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0", [])

    assert :ok = perform_job(Worker, Hexpm.Diff.Request.to_args(request))

    assert {:ok, %{total_diffs: 1, total_additions: 1, total_deletions: 1}, [_]} =
             Hexpm.Diff.fetch(request)

    assert {:discard, :invalid_args} = perform_job(Worker, %{"package" => package.name})
  end

  test "worker discards stale checksums" do
    package = insert(:package, name: "generator_worker_discard")
    insert_tarball_release(package, "1.0.0", %{"a" => "old"})
    insert_tarball_release(package, "2.0.0", %{"a" => "new"})
    {:ok, request} = Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0", [])

    stale_args =
      request
      |> Hexpm.Diff.Request.to_args()
      |> Map.put(:from_checksum, Base.encode16(<<0::256>>, case: :lower))

    assert {:discard, :checksum_mismatch} = perform_job(Worker, stale_args)
  end

  test "worker discards invalid tarballs" do
    package = insert(:package, name: "generator_worker_invalid")
    invalid = "not a tarball"
    checksum = :crypto.hash(:sha256, invalid)

    for version <- ["1.0.0", "2.0.0"] do
      insert(:release, package: package, version: version, outer_checksum: checksum)
      Hexpm.Store.put(:repo_bucket, "tarballs/#{package.name}-#{version}.tar", invalid, [])
    end

    {:ok, request} = Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0", [])

    assert {:discard, {:invalid_tarball, _reason}} =
             perform_job(Worker, Hexpm.Diff.Request.to_args(request))
  end

  defp put_limit(key, value) do
    original = Application.fetch_env!(:hexpm, key)
    Application.put_env(:hexpm, key, value)
    on_exit(fn -> Application.put_env(:hexpm, key, original) end)
  end

  defp per_file_git_diff(from_path, to_path, ignore_whitespace) do
    args =
      [
        "-c",
        "core.quotepath=false",
        "-c",
        "diff.algorithm=histogram",
        "diff",
        "--no-index",
        "--no-color"
      ] ++ if(ignore_whitespace, do: ["-w"], else: []) ++ [from_path, to_path]

    # Without GIT_DIR, git finds the repository of this checkout and uses its
    # object count to set the length of the abbreviated hashes.
    case System.cmd("git", args, stderr_to_stdout: true, env: [{"GIT_DIR", "/nonexistent"}]) do
      {"", 0} -> nil
      {output, 1} -> output
    end
  end

  defp sanitize(binary) do
    binary
    |> String.chunk(:valid)
    |> Enum.map_join(fn chunk ->
      if String.valid?(chunk), do: chunk, else: String.duplicate("?", byte_size(chunk))
    end)
  end
end
