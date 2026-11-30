defmodule HexpmWeb.ApiSpecValidationTest do
  use ExUnit.Case, async: true

  import Plug.Conn

  alias HexpmWeb.ApiSpecValidation

  defp response(path, status, content_type, body) do
    Plug.Test.conn(:get, path)
    |> put_resp_content_type(content_type, nil)
    |> resp(status, body)
  end

  defp json(path, status, body),
    do: response(path, status, "application/json", JSON.encode!(body))

  test "accepts a response that matches the spec" do
    assert :ok =
             ApiSpecValidation.validate(json("/api", 400, %{status: 400, message: "Bad request"}))
  end

  test "refuses a status the operation doesn't document" do
    assert {:error, message} = ApiSpecValidation.validate(json("/api", 418, %{status: 418}))
    assert message =~ "a status the operation getIndex doesn't document"
  end

  test "refuses a property the schema doesn't list" do
    conn = json("/api", 400, %{status: 400, message: "Bad request", extra: true})

    assert {:error, message} = ApiSpecValidation.validate(conn)
    assert message =~ "#/extra: Unexpected field: extra"
  end

  test "refuses a value that only casts to the documented type" do
    conn = json("/api", 400, %{status: "400", message: "Bad request"})

    assert {:error, message} = ApiSpecValidation.validate(conn)
    assert message =~ ~s(#/status: "400" isn't of type integer)
  end

  test "checks Erlang bodies like JSON bodies" do
    erlang = fn body ->
      response("/api", 400, "application/vnd.hex+erlang", :erlang.term_to_binary(body))
    end

    assert :ok = ApiSpecValidation.validate(erlang.(%{"status" => 400, "message" => "x"}))

    assert {:error, message} =
             ApiSpecValidation.validate(erlang.(%{"status" => 400, "extra" => true}))

    assert message =~ "Unexpected field: extra"
  end

  test "accepts 304 only where the operation documents it" do
    not_modified = fn path -> Plug.Test.conn(:get, path) |> resp(304, "") end

    assert :ok = ApiSpecValidation.validate(not_modified.("/api/packages/plug"))
    assert {:error, message} = ApiSpecValidation.validate(not_modified.("/api"))
    assert message =~ "a status the operation getIndex doesn't document"
  end

  test "ignores routes that aren't documented" do
    assert :ok = ApiSpecValidation.validate(json("/api/users/name/test", 418, %{}))
  end
end
