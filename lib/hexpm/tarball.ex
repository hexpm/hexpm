defmodule Hexpm.Tarball do
  @moduledoc """
  Unpacks package and docs tarballs with `:hex_tarball` in a separate process
  that is stopped when it runs for too long or uses too much memory.
  """

  @timeout 60_000
  @max_heap_bytes 256 * 1024 * 1024

  @spec unpack({:file, charlist()}, charlist() | :none) :: {:ok, map()} | {:error, term()}
  def unpack(input, output), do: run(fn -> :hex_tarball.unpack(input, output) end)

  @spec unpack_docs({:file, charlist()}, charlist()) :: :ok | {:error, term()}
  def unpack_docs(input, output), do: run(fn -> :hex_tarball.unpack_docs(input, output) end)

  @doc """
  Checks a docs tarball the way `unpack_docs/2` does, without extracting it.
  """
  @spec check_docs({:file, charlist()}) :: :ok | {:error, term()}
  def check_docs(input), do: run(fn -> :hex_tarball.check_docs(input) end)

  @spec format_error(term()) :: String.t()
  def format_error(:timeout), do: "tarball takes too long to unpack"
  def format_error(:out_of_memory), do: "tarball needs too much memory to unpack"
  def format_error(reason), do: List.to_string(:hex_tarball.format_error(reason))

  @doc """
  Runs `fun` in a process limited to `:timeout` milliseconds and
  `:max_heap_bytes` bytes of heap and referenced binaries.
  """
  @spec run((-> result), keyword()) :: result | {:error, :timeout | :out_of_memory}
        when result: term()
  def run(fun, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, @timeout)

    max_heap_words =
      div(Keyword.get(opts, :max_heap_bytes, @max_heap_bytes), :erlang.system_info(:wordsize))

    task =
      Task.Supervisor.async_nolink(Hexpm.Tasks, fn ->
        Process.flag(:max_heap_size, %{
          size: max_heap_words,
          kill: true,
          error_logger: false,
          include_shared_binaries: true
        })

        # Stops the task when the caller is gone and can't.
        {:ok, _} = :timer.kill_after(timeout + 1000)
        fun.()
      end)

    case Task.yield(task, timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      {:exit, :killed} -> {:error, :out_of_memory}
      {:exit, reason} -> exit(reason)
      nil -> {:error, :timeout}
    end
  end
end
