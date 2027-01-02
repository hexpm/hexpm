defmodule HexpmWeb.SocketSerializer do
  @moduledoc """
  Phoenix's V2 JSON serializer, raising a 400 exception for any client message it
  can't decode.
  """

  @behaviour Phoenix.Socket.Serializer

  alias Phoenix.Socket.V2.JSONSerializer

  @impl true
  defdelegate fastlane!(broadcast), to: JSONSerializer

  @impl true
  defdelegate encode!(message), to: JSONSerializer

  @impl true
  def decode!(message, opts) do
    JSONSerializer.decode!(message, opts)
  rescue
    _exception ->
      reraise Plug.BadRequestError, [message: "invalid socket message"], __STACKTRACE__
  end
end
