defmodule LoopyardRunner.Acp.Steps do
  @moduledoc """
  A harness's own tools and events. `use` this and answer what is different;
  everything else passes on to the next of the harness's steps, and then to
  what the bridge does with any ACP agent.
  """

  @typedoc "The bridge's state (`LoopyardRunner.Acp.Translate`)."
  @type t :: map()
  @type out :: list()

  @doc "One `session/update`, taken over whole."
  @callback update(t, map()) :: {t, out} | :pass

  @doc "A tool call as one of the tools Loopyard draws: its name and input."
  @callback shape(call :: map()) :: {binary(), map()} | :pass

  @doc "How a permission for this call is put: tool, input and a line on it."
  @callback ask(call :: map(), meta :: map() | nil) :: {binary(), map(), binary() | nil} | :pass

  @doc "What a finished call gave, as one frame."
  @callback result(id :: binary(), tool :: map(), status :: binary()) :: tuple() | :pass

  @doc "The turn ended (or was stopped): what is still open of this harness's."
  @callback ended(t, stopped :: boolean()) :: {t, out}

  defmacro __using__(_) do
    quote do
      @behaviour LoopyardRunner.Acp.Steps
      def update(_t, _update), do: :pass
      def shape(_call), do: :pass
      def ask(_call, _meta), do: :pass
      def result(_id, _tool, _status), do: :pass
      def ended(t, _stopped), do: {t, []}
      defoverridable LoopyardRunner.Acp.Steps
    end
  end
end
