defmodule Hexpm.Repository.StorageTest do
  use ExUnit.Case, async: true

  alias Hexpm.Repository.Storage

  describe "object_meta/3" do
    test "has the hash of the signed payload" do
      payload = :hex_registry.encode_names(%{repository: "hexpm", packages: [%{name: "ecto"}]})
      contents = Storage.sign_and_gzip(payload, :names)

      assert Storage.object_meta([contents], ["names", "registry"], 7) == [
               {"surrogate-key", "names registry"},
               {"surrogate-control", "public, max-age=604800"},
               {"write", "7"},
               {"payload-sha256", Base.encode16(:crypto.hash(:sha256, payload), case: :lower)}
             ]
    end
  end
end
