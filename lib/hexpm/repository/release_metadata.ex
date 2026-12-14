defmodule Hexpm.Repository.ReleaseMetadata do
  use Hexpm.Schema

  alias Hexpm.Docs.{Files, LinkPath, Source}

  @derive {HexpmWeb.Stale, last_modified: nil}

  # Build tools use the app name as the package's build directory name, so it's
  # a letter followed by letters, digits, "_" and "-"
  @app_format ~r/\A[a-zA-Z][a-zA-Z0-9_-]*\z/

  embedded_schema do
    field :app, :string
    field :build_tools, {:array, :string}
    field :elixir, :string
    field :source_url_pattern, :string
    field :source_paths, {:array, {:array, :string}}
    field :files, {:array, :string}, virtual: true
  end

  def changeset(meta, params) do
    cast(meta, params, ~w(app build_tools elixir files source_url_pattern source_paths)a)
    |> validate_required(~w(app build_tools files)a)
    |> validate_length(:app, count: :codepoints, max: 255)
    |> validate_format(:app, @app_format)
    |> validate_length(:build_tools, max: 16)
    |> validate_each_length(:build_tools, count: :codepoints, max: 255)
    |> validate_length(:elixir, count: :bytes, max: 255)
    |> validate_list_required(:build_tools)
    |> validate_list_required(:files, message: "package can't be empty")
    |> update_change(:build_tools, &Enum.uniq/1)
    |> validate_requirement(:elixir)
    |> validate_change(:source_url_pattern, fn field, value ->
      if Source.valid_pattern?(value), do: [], else: [{field, "is invalid"}]
    end)
    |> validate_length(:source_paths, max: 256)
    |> validate_encoded_size(:source_paths, max: 16_384)
    |> validate_source_paths()
  end

  defp validate_source_paths(%{valid?: false} = changeset), do: changeset

  defp validate_source_paths(changeset) do
    changeset
    |> update_change(:source_paths, fn paths -> paths && paths |> Enum.uniq() |> Enum.sort() end)
    |> validate_change(:source_paths, fn field, paths ->
      pattern = get_field(changeset, :source_url_pattern)
      documents = get_field(changeset, :files) |> Files.resolve_all() |> Map.values()

      valid? =
        Enum.all?(paths, fn
          [doc, target, path, type] when type in ["file", "directory"] ->
            doc in documents and is_binary(target) and LinkPath.normalize(target) == target and
              LinkPath.relative?(path)

          _ ->
            false
        end)

      if paths == [] or
           (valid? and Source.rooted?(Source.route(pattern)) and
              Enum.uniq_by(paths, &Enum.take(&1, 2)) == paths) do
        []
      else
        [{field, "is invalid"}]
      end
    end)
  end
end
