defmodule Hexpm.Accounts.EmailDomains.Resolver do
  @doc """
  Whether the domain exists in DNS: `:exists`, or `:nxdomain` when a name
  server answered that it doesn't. Raises when no server answered.

  See `Hexpm.Accounts.OrganizationDomains.Resolver` for why this goes through
  `:inet_res.resolve/4` with `nxdomain_reply`.
  """
  def lookup(domain, opts \\ []) do
    case :inet_res.resolve(domain ++ ~c".", :in, :ns, [nxdomain_reply: true] ++ opts) do
      {:ok, _message} -> :exists
      {:error, {:nxdomain, _message}} -> :nxdomain
      {:error, reason} -> raise "DNS lookup for #{domain} failed: #{inspect(reason)}"
    end
  end
end
