defmodule Loopyard.Alerts.Delivery do
  @moduledoc """
  What carries alerts to people. Given what one look came to:

      {:send, id, %Loopyard.Alerts.Alert{}, [person id]}
      {:withdraw, id, [person id]}

  `:ok` when it is dealt with, carried or not (nobody has a phone here);
  `:later` when it could not be handed over and is worth another try.
  """
  alias Loopyard.Alerts.Alert

  @callback deliver([
              {:send, String.t(), Alert.t(), [String.t()]} | {:withdraw, String.t(), [String.t()]}
            ]) ::
              :ok | :later
end
