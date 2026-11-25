defmodule HexpmWeb.ApiSpecValidation do
  @moduledoc """
  Checks every response of the documented API that a test receives against
  `HexpmWeb.ApiSpec`.

  A telemetry handler validates the response when the endpoint finishes and
  records failures for the test process, and `HexpmWeb.ConnCase` fails the test
  when it exits with recorded failures. Response schemas are checked strictly:
  objects can't have properties the spec doesn't list, and values must have
  their JSON type without the coercion casting does, so `"1"` isn't an integer.
  Erlang bodies are checked like JSON bodies, Elixir bodies aren't checked.
  """

  alias OpenApiSpex.{Cast, MediaType, OpenApi, Operation, Reference, Response, Schema}

  @table __MODULE__
  @handler_id __MODULE__
  @json_types ["application/json", "application/vnd.hex+json"]

  def attach() do
    :ets.new(@table, [:public, :named_table, :bag])

    :telemetry.attach(
      @handler_id,
      [:phoenix, :endpoint, :stop],
      &__MODULE__.handle_event/4,
      nil
    )
  end

  @doc false
  def handle_event(_event, _measurements, %{conn: conn}, _config) do
    # :telemetry detaches a handler that raises, which would stop validation for
    # every later test.
    result =
      try do
        validate(conn)
      rescue
        exception ->
          {:error,
           "#{conn.method} #{conn.request_path} raised while validating:\n" <>
             Exception.format(:error, exception, __STACKTRACE__)}
      end

    case result do
      :ok -> :ok
      {:error, message} -> :ets.insert(@table, {self(), message})
    end
  end

  @doc """
  Returns the failures recorded for `pid` and clears them.
  """
  def take_failures(pid) do
    @table
    |> :ets.take(pid)
    |> Enum.map(fn {_pid, message} -> message end)
  end

  @doc """
  Validates the response in `conn` against the spec.
  """
  def validate(conn) do
    verb = conn.method |> String.downcase() |> String.to_atom()

    with %{route: route, plug: plug} <-
           Phoenix.Router.route_info(HexpmWeb.Router, conn.method, conn.request_path, conn.host),
         true <- HexpmWeb.ApiSpec.documented_route?(%{path: route, plug: plug, verb: verb}) do
      spec = spec()
      request = "#{conn.method} #{conn.request_path} (#{route}) returned #{conn.status}"

      case operation(spec, route, verb) do
        %Operation{} = operation -> validate_response(conn, operation, spec, request)
        nil -> {:error, "#{request}, but the route has no operation in the API spec"}
      end
    else
      _ -> :ok
    end
  end

  defp validate_response(conn, operation, spec, request) do
    case Map.get(operation.responses || %{}, conn.status) do
      nil ->
        {:error, "#{request}, a status the operation #{operation.operationId} doesn't document"}

      %Response{} = response ->
        validate_body(conn, response, spec, request)
    end
  end

  defp validate_body(conn, response, spec, request) do
    content_type = content_type(conn)
    content = response.content || %{}

    cond do
      conn.method == "HEAD" or conn.resp_body in [nil, ""] ->
        :ok

      content_type == "application/vnd.hex+elixir" ->
        :ok

      content_type in ["application/vnd.hex+erlang" | @json_types] ->
        case content do
          %{"application/json" => %MediaType{schema: schema}} when schema != nil ->
            body = IO.iodata_to_binary(conn.resp_body)

            body =
              if content_type in @json_types,
                do: JSON.decode!(body),
                else: :erlang.binary_to_term(body)

            check(body, schema, spec, request)

          _ ->
            {:error,
             "#{request} with a #{content_type} body, but the response documents no JSON schema"}
        end

      Map.has_key?(content, content_type) ->
        :ok

      true ->
        {:error, "#{request} with content type #{inspect(content_type)}, which isn't documented"}
    end
  end

  defp check(body, schema, spec, request) do
    errors =
      case OpenApiSpex.cast_value(body, schema, spec) do
        {:ok, _value} -> []
        {:error, errors} -> Enum.map(errors, &Cast.Error.message_with_path/1)
      end

    case errors ++ type_errors(body, schema, spec.components.schemas || %{}, "#") do
      [] ->
        :ok

      errors ->
        messages = Enum.map_join(errors, "\n", &"  #{&1}")
        {:error, "#{request}, a body that doesn't match the API spec:\n#{messages}"}
    end
  end

  # Casting accepts "1" for an integer and "true" for a boolean, so check the
  # JSON types separately.
  defp type_errors(value, %Reference{} = reference, schemas, path) do
    type_errors(value, OpenApiSpex.resolve_schema(reference, schemas), schemas, path)
  end

  defp type_errors(nil, _schema, _schemas, _path), do: []

  defp type_errors(value, %Schema{oneOf: [_ | _] = alternatives}, schemas, path),
    do: alternative_type_errors(value, alternatives, schemas, path)

  defp type_errors(value, %Schema{anyOf: [_ | _] = alternatives}, schemas, path),
    do: alternative_type_errors(value, alternatives, schemas, path)

  defp type_errors(value, %Schema{type: type} = schema, schemas, path) do
    cond do
      type in [nil, :object] and is_map(value) ->
        Enum.flat_map(value, fn {key, value} ->
          case property_schema(schema, key) do
            nil -> []
            schema -> type_errors(value, schema, schemas, "#{path}/#{key}")
          end
        end)

      type == :array and is_list(value) ->
        value
        |> Enum.with_index()
        |> Enum.flat_map(fn {value, index} ->
          type_errors(value, schema.items, schemas, "#{path}/#{index}")
        end)

      type == nil or json_type?(type, value) ->
        []

      true ->
        ["#{path}: #{inspect(value)} isn't of type #{type}"]
    end
  end

  defp type_errors(_value, _schema, _schemas, _path), do: []

  defp alternative_type_errors(value, alternatives, schemas, path) do
    errors = Enum.map(alternatives, &type_errors(value, &1, schemas, path))
    if [] in errors, do: [], else: List.flatten(errors)
  end

  defp property_schema(%Schema{properties: properties, additionalProperties: additional}, key) do
    properties = properties || %{}

    Map.get(properties, key) ||
      Enum.find_value(properties, fn {name, schema} -> to_string(name) == key && schema end) ||
      if(match?(%{}, additional), do: additional)
  end

  defp json_type?(:boolean, value), do: is_boolean(value)
  defp json_type?(:integer, value), do: is_integer(value)
  defp json_type?(:number, value), do: is_number(value)
  defp json_type?(:string, value), do: is_binary(value)
  defp json_type?(:object, value), do: is_map(value)
  defp json_type?(:array, value), do: is_list(value)

  defp operation(spec, route, verb) do
    path = HexpmWeb.ApiSpec.open_api_path(route)

    case spec.paths do
      %{^path => path_item} -> Map.get(path_item, verb)
      _ -> nil
    end
  end

  defp content_type(conn) do
    case Plug.Conn.get_resp_header(conn, "content-type") do
      [value | _] -> value |> String.split(";") |> hd() |> String.trim()
      [] -> nil
    end
  end

  defp spec() do
    case :persistent_term.get(@table, nil) do
      nil ->
        spec = strict_spec(HexpmWeb.ApiSpec.spec())
        :persistent_term.put(@table, spec)
        spec

      spec ->
        spec
    end
  end

  defp strict_spec(%OpenApi{} = spec) do
    schemas =
      Map.new(spec.components.schemas || %{}, fn {name, schema} -> {name, strict(schema)} end)

    paths =
      Map.new(spec.paths, fn {path, path_item} ->
        path_item =
          path_item
          |> Map.from_struct()
          |> Enum.reduce(path_item, fn
            {verb, %Operation{} = operation}, path_item ->
              Map.put(path_item, verb, strict_operation(operation))

            _, path_item ->
              path_item
          end)

        {path, path_item}
      end)

    %{spec | paths: paths, components: %{spec.components | schemas: schemas}}
  end

  defp strict_operation(operation) do
    responses =
      Map.new(operation.responses || %{}, fn
        {status, %Response{content: content} = response} when is_map(content) ->
          content =
            Map.new(content, fn {type, media_type} ->
              {type, %{media_type | schema: strict(media_type.schema)}}
            end)

          {status, %{response | content: content}}

        other ->
          other
      end)

    %{operation | responses: responses}
  end

  defp strict(%Schema{} = schema) do
    schema = %{
      schema
      | properties: strict_map(schema.properties),
        items: strict(schema.items),
        allOf: strict_list(schema.allOf),
        oneOf: strict_list(schema.oneOf),
        anyOf: strict_list(schema.anyOf),
        additionalProperties: strict(schema.additionalProperties)
    }

    if schema.properties != nil and schema.additionalProperties == nil do
      %{schema | additionalProperties: false}
    else
      schema
    end
  end

  defp strict(other), do: other

  defp strict_map(nil), do: nil
  defp strict_map(map), do: Map.new(map, fn {key, schema} -> {key, strict(schema)} end)

  defp strict_list(nil), do: nil
  defp strict_list(list), do: Enum.map(list, &strict/1)
end
