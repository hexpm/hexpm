defmodule Hexpm.TarballTest do
  use ExUnit.Case, async: true

  alias Hexpm.Tarball

  @moduletag :tmp_dir

  test "unpacks package and docs tarballs", %{tmp_dir: tmp_dir} do
    metadata = %{
      name: "foo",
      version: "1.0.0",
      app: "foo",
      build_tools: ["mix"],
      requirements: %{}
    }

    {:ok, %{tarball: tarball}} = :hex_tarball.create(metadata, [{~c"mix.exs", "mix"}])
    {:ok, docs} = :hex_tarball.create_docs([{~c"index.html", "docs"}])
    File.write!(Path.join(tmp_dir, "package.tar"), tarball)
    File.write!(Path.join(tmp_dir, "docs.tar.gz"), docs)
    package_dir = Path.join(tmp_dir, "package")
    docs_dir = Path.join(tmp_dir, "docs")

    assert {:ok, %{metadata: %{"name" => "foo"}}} =
             Tarball.unpack(
               {:file, to_charlist(Path.join(tmp_dir, "package.tar"))},
               to_charlist(package_dir)
             )

    assert File.read!(Path.join(package_dir, "mix.exs")) == "mix"

    assert Tarball.unpack_docs(
             {:file, to_charlist(Path.join(tmp_dir, "docs.tar.gz"))},
             to_charlist(docs_dir)
           ) ==
             :ok

    assert File.read!(Path.join(docs_dir, "index.html")) == "docs"
  end

  test "returns the error of a tarball that can't be unpacked", %{tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "bad.tar")
    File.write!(path, "not a tarball")

    assert {:error, reason} = Tarball.unpack({:file, to_charlist(path)}, :none)
    assert Tarball.format_error(reason) == "tarball error, Unexpected end of file"
  end

  describe "run/2" do
    test "stops a function that runs for too long" do
      parent = self()

      assert Tarball.run(
               fn ->
                 send(parent, {:running, self()})
                 Process.sleep(:infinity)
               end,
               timeout: 50
             ) == {:error, :timeout}

      assert_received {:running, pid}
      refute Process.alive?(pid)
      assert Tarball.format_error(:timeout) == "tarball takes too long to unpack"
    end

    test "stops the function after the timeout when the caller is gone" do
      test = self()

      caller =
        spawn(fn ->
          Tarball.run(
            fn ->
              send(test, {:running, self()})
              Process.sleep(:infinity)
            end,
            timeout: 50
          )
        end)

      assert_receive {:running, pid}
      ref = Process.monitor(pid)
      Process.exit(caller, :kill)
      assert_receive {:DOWN, ^ref, :process, ^pid, :killed}, 2000
    end

    test "stops a function that builds too large a heap" do
      assert Tarball.run(fn -> Enum.to_list(1..10_000_000) end, max_heap_bytes: 1024 * 1024) ==
               {:error, :out_of_memory}

      assert Tarball.format_error(:out_of_memory) == "tarball needs too much memory to unpack"
    end

    test "stops a function that holds too large a binary" do
      fun = fn ->
        binary = :binary.copy(<<0>>, 64 * 1024 * 1024)
        :erlang.garbage_collect()
        byte_size(binary)
      end

      assert Tarball.run(fun, max_heap_bytes: 1024 * 1024) == {:error, :out_of_memory}
    end

    @tag :capture_log
    test "exits when the function crashes" do
      assert catch_exit(Tarball.run(fn -> exit(:boom) end)) == :boom
    end
  end
end
