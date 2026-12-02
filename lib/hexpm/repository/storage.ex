defmodule Hexpm.Repository.Storage do
  @moduledoc """
  Low-level helpers shared by registry and policy builders for signing
  protobuf payloads and writing them to the repository bucket.
  """

  alias Hexpm.Repo
  alias Hexpm.Repository.SigningKey

  @doc """
  Signs the given encoded protobuf payload of `resource` with the
  configured private key and the registry signing keys, and returns the
  gzipped result.
  """
  @spec sign_and_gzip(binary(), :names | :versions | :package | :policy) :: binary()
  def sign_and_gzip(payload, resource) do
    private_key = Application.fetch_env!(:hexpm, :private_key)
    signing_keys = Enum.map(SigningKey.registry_keys(), &SigningKey.to_hex_core/1)

    resource
    |> :hex_registry.sign_protobuf(payload, private_key, signing_keys)
    |> :zlib.gzip()
  end

  @doc """
  Writes `contents`, the result of `sign_and_gzip/2`, to `key` in the repo
  bucket along with the standard surrogate-key/surrogate-control metadata,
  the write number the purge check compares against, the hash of the signed
  payload and the supplied `cache_control` value. Returns the object's ETag
  as the store reports it.
  """
  @spec put_object(String.t(), iodata(), [String.t()], String.t(), pos_integer()) :: String.t()
  def put_object(key, contents, surrogate_keys, cache_control, write) do
    Repo.write_mode!()

    opts = [cache_control: cache_control, meta: object_meta(contents, surrogate_keys, write)]
    {:ok, %{etag: etag}} = Hexpm.Store.put(:repo_bucket, key, contents, opts)
    etag
  end

  @doc false
  # The CDN signs payload-sha256 into the freshness header of its responses,
  # without reading the body.
  def object_meta(contents, surrogate_keys, write) do
    %{payload: payload} =
      contents |> IO.iodata_to_binary() |> :zlib.gunzip() |> :hex_registry.decode_signed()

    [
      {"surrogate-key", Enum.join(surrogate_keys, " ")},
      {"surrogate-control", "public, max-age=604800"},
      {"write", Integer.to_string(write)},
      {"payload-sha256", Base.encode16(:crypto.hash(:sha256, payload), case: :lower)}
    ]
  end

  @doc """
  Deletes an object from the repo bucket.
  """
  @spec delete_object(String.t()) :: term()
  def delete_object(key) do
    Repo.write_mode!()
    Hexpm.Store.delete(:repo_bucket, key)
  end
end
