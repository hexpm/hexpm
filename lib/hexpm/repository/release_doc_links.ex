defmodule Hexpm.Repository.ReleaseDocLinks do
  use Hexpm.Schema

  @primary_key false
  schema "release_doc_links" do
    belongs_to :release, Release, primary_key: true
    field :checksum, :binary
    field :links, :map
    timestamps()
  end
end
