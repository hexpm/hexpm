defmodule HexpmWeb.RateLimitPubSub do
  use GenServer
  alias HexpmWeb.Plugs.Attack

  def start_link(_) do
    GenServer.start_link(__MODULE__, [], name: __MODULE__)
  end

  def broadcast(key, time) do
    server = GenServer.whereis(__MODULE__)
    Phoenix.PubSub.broadcast_from!(Hexpm.PubSub, server, "ratelimit", {:throttle, key, time})
  end

  def init([]) do
    Phoenix.PubSub.subscribe(Hexpm.PubSub, "ratelimit")
    {:ok, []}
  end

  def handle_info({:throttle, {:user, user_id}, time}, []) do
    Attack.user_throttle(user_id, time: time)
    {:noreply, []}
  end

  def handle_info({:throttle, {:organization, organization_id}, time}, []) do
    Attack.organization_throttle(organization_id, time: time)
    {:noreply, []}
  end

  def handle_info({:throttle, {:workload_identity, workload_identity_id}, time}, []) do
    Attack.workload_identity_throttle(workload_identity_id, time: time)
    {:noreply, []}
  end

  def handle_info({:throttle, {:ip, ip}, time}, []) do
    Attack.ip_throttle(ip, time: time)
    {:noreply, []}
  end

  def handle_info({:throttle, {:readme_ip, ip}, time}, []) do
    Attack.readme_ip_throttle(ip, time: time)
    {:noreply, []}
  end

  def handle_info({:throttle, {:authentication_failure_ip, ip}, time}, []) do
    Attack.authentication_failure_ip_throttle(ip, time: time)
    {:noreply, []}
  end

  def handle_info({:throttle, {:scim_connection, connection_id}, time}, []) do
    Attack.scim_connection_throttle(connection_id, time: time)
    {:noreply, []}
  end

  def handle_info({:throttle, {:diff, identity}, time}, []) do
    Attack.diff_throttle(identity, time: time)
    {:noreply, []}
  end

  def handle_info({:throttle, {:sso_start_user, user_id, organization_id}, time}, []) do
    Attack.sso_start_user_throttle(user_id, organization_id, time: time)
    {:noreply, []}
  end

  def handle_info({:throttle, {:sso_start_ip, ip}, time}, []) do
    Attack.sso_start_ip_throttle(ip, time: time)
    {:noreply, []}
  end

  def handle_info({:throttle, {:sso_start_organization, organization_id, ip}, time}, []) do
    Attack.sso_start_organization_throttle(organization_id, ip, time: time)
    {:noreply, []}
  end

  def handle_info({:throttle, {:sso_callback_ip, ip}, time}, []) do
    Attack.sso_callback_ip_throttle(ip, time: time)
    {:noreply, []}
  end

  def handle_info({:throttle, {:workload_identity_mint, key}, time}, []) do
    Attack.workload_identity_mint_throttle(key, time: time)
    {:noreply, []}
  end

  def handle_info({:throttle, {:workload_identity_mint_ip, ip}, time}, []) do
    Attack.workload_identity_mint_ip_throttle(ip, time: time)
    {:noreply, []}
  end

  def handle_info({:throttle, {:workload_identity_lookup, user_id}, time}, []) do
    Attack.workload_identity_lookup_throttle(user_id, time: time)
    {:noreply, []}
  end

  # A pod on another release can broadcast a key this one doesn't know.
  def handle_info({:throttle, _key, _time}, []) do
    {:noreply, []}
  end
end
