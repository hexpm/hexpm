defmodule Hexpm.TarballHelpers do
  @moduledoc false

  # `:hex_tarball.create` rejects symlinks, but tarballs published by old Hex
  # clients contain them, so rebuild contents.tar.gz with the links added and
  # recompute both checksums.
  def add_symlinks(tarball, symlinks) do
    root = Hexpm.TmpDir.tmp_dir("tarball-symlinks")
    {:ok, outer} = :erl_tar.extract({:binary, tarball}, [:memory])
    outer = Map.new(outer, fn {name, binary} -> {List.to_string(name), binary} end)
    version = Map.fetch!(outer, "VERSION")
    metadata_binary = Map.fetch!(outer, "metadata.config")

    contents_dir = Path.join(root, "contents")
    File.mkdir_p!(contents_dir)

    :ok =
      :erl_tar.extract({:binary, Map.fetch!(outer, "contents.tar.gz")}, [
        :compressed,
        {:cwd, to_charlist(contents_dir)}
      ])

    for {relative, target} <- symlinks do
      path = Path.join(contents_dir, relative)
      File.mkdir_p!(Path.dirname(path))
      File.ln_s!(target, path)
    end

    entries =
      for relative <- tree_entries(contents_dir, ""),
          do: {to_charlist(relative), to_charlist(Path.join(contents_dir, relative))}

    contents_path = Path.join(root, "contents.tar.gz")
    :ok = :erl_tar.create(to_charlist(contents_path), entries, [:compressed])
    contents = File.read!(contents_path)
    inner_checksum = :crypto.hash(:sha256, [version, metadata_binary, contents])

    outer_path = Path.join(root, "outer.tar")

    :ok =
      :erl_tar.create(
        to_charlist(outer_path),
        [
          {~c"VERSION", version},
          {~c"CHECKSUM", Base.encode16(inner_checksum)},
          {~c"metadata.config", metadata_binary},
          {~c"contents.tar.gz", contents}
        ],
        []
      )

    new_tarball = File.read!(outer_path)

    %{
      tarball: new_tarball,
      inner_checksum: inner_checksum,
      outer_checksum: :crypto.hash(:sha256, new_tarball)
    }
  end

  @doc """
  Builds a ustar entry by hand, for entry types and header layouts that
  `:erl_tar.create` doesn't write.
  """
  def tar_entry(name, typeflag, data \\ "", mode \\ 0o644, linkname \\ "") do
    size = if typeflag in [?1, ?2, ?5], do: 0, else: byte_size(data)

    header =
      IO.iodata_to_binary([
        pad(name, 100),
        pad(String.pad_leading(Integer.to_string(mode, 8), 7, "0"), 8),
        pad("0000000", 8),
        pad("0000000", 8),
        pad(String.pad_leading(Integer.to_string(size, 8), 11, "0"), 12),
        pad("00000000000", 12),
        "        ",
        typeflag,
        pad(linkname, 100),
        "ustar\0",
        "00",
        pad("", 247)
      ])

    checksum = for <<byte <- header>>, reduce: 0, do: (acc -> acc + byte)
    checksum = String.pad_leading(Integer.to_string(checksum, 8), 6, "0") <> "\0 "
    <<before::binary-148, _::binary-8, rest::binary>> = header
    data = if size == 0, do: "", else: pad(data, byte_size(data) + padding(byte_size(data)))

    before <> checksum <> rest <> data
  end

  def tar_end, do: <<0::size(1024 * 8)>>

  defp pad(binary, size), do: binary <> :binary.copy(<<0>>, size - byte_size(binary))

  defp padding(size), do: rem(512 - rem(size, 512), 512)

  defp tree_entries(root, relative) do
    full = if relative == "", do: root, else: Path.join(root, relative)

    Enum.flat_map(File.ls!(full), fn name ->
      entry = if relative == "", do: name, else: relative <> "/" <> name

      case File.lstat!(Path.join(root, entry)).type do
        :directory -> tree_entries(root, entry)
        _file_or_link -> [entry]
      end
    end)
  end
end
