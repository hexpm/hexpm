defmodule Hexpm.Repository.ReleaseMetadataTest do
  use ExUnit.Case, async: true
  alias Hexpm.Repository.ReleaseMetadata

  @pattern "https://github.com/org/repo/blob/#{String.duplicate("a", 40)}/pkg/%{path}"
  @entry ["README.md", "examples", "pkg/examples", "directory"]

  defp changeset(pattern, paths) do
    ReleaseMetadata.changeset(%ReleaseMetadata{}, %{
      app: "demo",
      files: ["README.md"],
      build_tools: ["mix"],
      source_url_pattern: pattern,
      source_paths: paths
    })
  end

  test "accepts optional source information and deduplicates entries" do
    assert changeset(nil, nil).valid?
    assert changeset("https://source.example/view/%{path}", nil).valid?
    changeset = changeset(@pattern, [@entry, @entry])
    assert changeset.valid?
    assert changeset.changes.source_paths == [@entry]
  end

  test "structured metadata identifies the project directory even for named refs" do
    params = %{
      app: "demo",
      files: ["README.md"],
      build_tools: ["mix"],
      source_url: "https://github.com/org/repo",
      source_ref: "release/1",
      source_directory: "pkg",
      source_paths: [@entry]
    }

    assert ReleaseMetadata.changeset(%ReleaseMetadata{}, params).valid?

    for {field, value} <- [
          source_url: "https://user:pass@example.org/repo",
          source_url: "https://github.com/org/repo?secret",
          source_url: "https://example.org/repo",
          source_directory: "a/../b",
          source_ref: "../main",
          source_ref: "/path",
          source_directory: "a\\b",
          source_url_pattern: "https://example.org/custom/%{path}"
        ] do
      refute ReleaseMetadata.changeset(%ReleaseMetadata{}, Map.put(params, field, value)).valid?
    end
  end

  test "rejects malformed or ambiguous patterns" do
    for pattern <- [
          "http://example.org/%{path}",
          "https://secret@host/%{path}",
          "https://host/path",
          "https://host/%{path}/%{path}",
          "https://%{path}/file",
          "https://host/%2E%2E/%{path}",
          "https://host/%2F/%{path}",
          "https://host/%{path}#L%{line}"
        ] do
      refute changeset(pattern, nil).valid?, pattern
    end

    refute changeset("https://host/%{path}", [@entry]).valid?

    for ref <- ["feature/branch", "release-1.0/hotfix"] do
      pattern = "https://github.com/org/repo/blob/#{ref}/%{path}"
      assert changeset(pattern, nil).valid?
      refute changeset(pattern, [@entry]).valid?
    end
  end

  test "rejects invalid and conflicting source paths" do
    for paths <- [
          [["a"]],
          [nil],
          [List.replace_at(@entry, 0, "OTHER.md")],
          [List.replace_at(@entry, 2, "../outside")],
          [List.replace_at(@entry, 3, "other")],
          [@entry, List.replace_at(@entry, 2, "other")],
          List.duplicate(@entry, 257)
        ] do
      refute changeset(@pattern, paths).valid?
    end
  end
end
