defmodule Loopyard.TestDelivery do
  @moduledoc "Alerts as a test sees them: said on \"test-alerts\" (`Loopyard.subscribe/1`)."
  @behaviour Loopyard.Alerts.Delivery

  @impl true
  def deliver(out) do
    Loopyard.broadcast("test-alerts", {:alerts, out})
    Application.get_env(:loopyard, :test_delivery_says, :ok)
  end
end
