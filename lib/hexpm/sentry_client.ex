defmodule Hexpm.SentryClient do
  @behaviour Sentry.HTTPClient

  @impl true
  def child_spec do
    Supervisor.child_spec({Finch, name: __MODULE__, pools: %{default: pool()}}, id: __MODULE__)
  end

  @doc false
  def pool() do
    case Hexpm.HTTP.proxy() do
      nil -> [conn_max_idle_time: 5_000]
      proxy -> [conn_max_idle_time: 5_000, conn_opts: [proxy: proxy]]
    end
  end

  @impl true
  def post(url, headers, body) do
    request = Finch.build(:post, url, headers, body)

    case Finch.request(request, __MODULE__) do
      {:ok, %Finch.Response{status: status, headers: headers, body: body}} ->
        {:ok, status, headers, body}

      {:error, error} ->
        {:error, error}
    end
  end
end
