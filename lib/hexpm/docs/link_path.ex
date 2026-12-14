defmodule Hexpm.Docs.LinkPath do
  @moduledoc """
  Package paths are decoded filenames. Decode URL segments at the boundary,
  before normalizing dot segments, and encode each segment on output.
  """

  def decode(path) when is_binary(path) and byte_size(path) <= 2048 do
    unless Regex.match?(~r/%(?:2f|5c)|%(?![0-9a-f]{2})/i, path) do
      path |> URI.decode() |> normalize()
    end
  end

  def decode(_), do: nil

  def normalize(path) when is_binary(path) and byte_size(path) <= 4096 do
    if String.valid?(path) and not Regex.match?(~r/[\x00-\x1f\x7f\\]/, path) do
      path
      |> String.split("/", trim: true)
      |> Enum.reduce([], fn
        ".", acc -> acc
        "..", [segment | rest] when segment != ".." -> rest
        segment, acc -> [segment | acc]
      end)
      |> Enum.reverse()
      |> Enum.join("/")
      |> case do
        "" -> nil
        normalized -> normalized
      end
    end
  end

  def normalize(_), do: nil

  def relative?(path) do
    is_binary(path) and path != ".." and not String.starts_with?(path, "../") and
      path == normalize(path)
  end

  def encode(path), do: URI.encode(path, &(&1 == ?/ or URI.char_unreserved?(&1)))
end
