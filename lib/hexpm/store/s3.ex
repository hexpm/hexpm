defmodule Hexpm.Store.S3 do
  @behaviour Hexpm.Store.Behaviour

  alias ExAws.S3

  def list_objects(bucket, prefix) do
    S3.list_objects(bucket(bucket), prefix: prefix)
    |> ExAws.stream!(request_options(bucket))
    |> Stream.map(&%{key: &1.key, last_modified: parse_last_modified(&1.last_modified)})
  end

  def list_prefixes(bucket, prefix) do
    list_level(bucket, prefix, fn body -> Enum.map(body.common_prefixes, & &1.prefix) end)
  end

  def list_direct_objects(bucket, prefix) do
    list_level(bucket, prefix, fn body ->
      Enum.map(
        body.contents,
        &%{key: &1.key, last_modified: parse_last_modified(&1.last_modified)}
      )
    end)
  end

  defp list_level(bucket, prefix, items) do
    Stream.unfold(:start, fn
      nil ->
        nil

      marker ->
        opts = [prefix: prefix, delimiter: "/"]
        opts = if marker == :start, do: opts, else: Keyword.put(opts, :marker, marker)

        %{body: body} =
          S3.list_objects(bucket(bucket), opts)
          |> ExAws.request!(request_options(bucket))

        next = if body.is_truncated == "true", do: body.next_marker
        {items.(body), next}
    end)
    |> Stream.flat_map(& &1)
  end

  defp parse_last_modified(value) do
    {:ok, datetime, _offset} = DateTime.from_iso8601(value)
    datetime
  end

  def get(bucket, key, opts) do
    S3.get_object(bucket(bucket), key, opts)
    |> ExAws.request(request_options(bucket))
    |> case do
      {:ok, %{body: body}} -> body
      {:error, {:http_error, 404, _}} -> nil
    end
  end

  def size(bucket, key) do
    S3.head_object(bucket(bucket), key)
    |> ExAws.request(request_options(bucket))
    |> case do
      {:ok, %{headers: headers}} -> headers |> header!("content-length") |> String.to_integer()
      {:error, {:http_error, 404, _}} -> nil
    end
  end

  def stream(bucket, key) do
    case size(bucket, key) do
      nil ->
        nil

      _size ->
        S3.download_file(bucket(bucket), key, :memory)
        |> ExAws.stream!(request_options(bucket))
    end
  end

  def get_to_file(bucket, key, destination, _opts) do
    case size(bucket, key) do
      nil ->
        nil

      _size ->
        S3.download_file(bucket(bucket), key, destination)
        |> ExAws.request(request_options(bucket))
        |> case do
          {:ok, _result} -> :ok
          {:error, exception} when is_exception(exception) -> raise exception
          {:error, reason} -> raise "S3 download failed: #{inspect(reason)}"
        end
    end
  end

  def put(bucket, key, blob, opts) do
    %{headers: headers} =
      S3.put_object(bucket(bucket), key, blob, opts)
      |> ExAws.request!(request_options(bucket))

    {:ok, %{etag: header!(headers, "etag")}}
  end

  def put_file(bucket, key, path, opts) do
    %{body: %{etag: etag}} =
      path
      |> S3.Upload.stream_file()
      |> S3.upload(bucket(bucket), key, opts)
      |> ExAws.request!(request_options(bucket))

    {:ok, %{etag: etag}}
  end

  def delete(bucket, key) do
    S3.delete_object(bucket(bucket), key)
    |> ExAws.request!(request_options(bucket))
  end

  def delete_many(bucket, keys) do
    # AWS doesn't like concurrent delete requests
    keys
    |> Stream.chunk_every(1000, 1000, [])
    |> Enum.each(fn chunk ->
      S3.delete_multiple_objects(bucket(bucket), chunk)
      |> ExAws.request!(request_options(bucket))
    end)
  end

  defp header!(headers, name) do
    Enum.find_value(headers, fn {key, value} ->
      if String.downcase(key) == name, do: List.wrap(value) |> hd()
    end) || raise "S3 response is missing #{name}"
  end

  defp bucket(binary) when is_binary(binary) do
    Enum.at(String.split(binary, ",", parts: 2), 1)
  end

  defp request_options(bucket) do
    region = bucket |> String.split(",", parts: 2) |> hd()

    if Application.get_env(:hexpm, :aws_web_identity) do
      case :aws_credentials.get_credentials() do
        %{access_key_id: id, secret_access_key: key, token: token} ->
          [region: region, access_key_id: id, secret_access_key: key, security_token: token]

        _ ->
          raise "AWS web identity credentials are unavailable"
      end
    else
      [region: region]
    end
  end
end
