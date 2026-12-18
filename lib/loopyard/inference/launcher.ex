defmodule Loopyard.Inference.Launcher do
  @moduledoc """
  Builds the runner specification for a provider. A launcher can defer a
  start while installing its CLI, or report that the runner needs upgrading.
  """

  @callback launch(
              agent :: %Loopyard.Agent{},
              credential :: binary(),
              facts :: map(),
              tools :: tuple(),
              files :: binary() | nil,
              version :: binary() | nil
            ) :: map() | {:wait, binary()} | {:error, binary()}

  @callback current_version(map()) :: binary() | nil
end
