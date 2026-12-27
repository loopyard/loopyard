defmodule Loopyard.StateVersion do
  @moduledoc """
  The state version of a process that outlives a deploy (`Loopyard.Deploy`).

      use Loopyard.StateVersion, version: 2, keys: [:relay, :links, :seen], converts: [1]

  Goes after `use GenServer`. Options:

    * `version:` a number, raised whenever the shape of the state changes
    * `keys:` the state's shape: the keys of its map (or struct), `[]` for a
      process that keeps nothing (`nil`), or `:any` for a state that is no map of
      fixed keys. `test/loopyard/state_versions_test.exs` holds every process
      of a running server to it, so a shape cannot change unnoticed.
    * `inner:` the same for a map kept under one of those keys, when it is
      there: `inner: [move: [:to, :stage]]`
    * `converts:` the versions `code_change/3` converts from, and back to
    * `handler: true` for a module that answers for another library's
      process (a Tether handler, a socket): `keys:` are then what it keeps
      there. Such state has no conversion: a new version restarts.
    * `tables:` the named ETS tables the process owns whose contents are
      converted with it: copied before, and put back exactly if a
      conversion fails

  A conversion is OTP's `code_change/3`, run in the suspended process:
  `code_change(1, state, _)` from version 1, and
  `code_change({:down, 1}, state, kept)` back to it, given what the process
  holds by then and the copy of its state from before (`kept`).

  A new shape, or an `init/1` that starts differently, without a new
  version is a deploy that restarts the server.

  The callbacks also run through `Loopyard.Deploy.Trial.run/4`: while new
  code is on trial, one that raises holds the process where it is instead
  of ending it, until the old code is back.
  """

  @callbacks [handle_call: 3, handle_cast: 2, handle_info: 2, handle_continue: 2]

  defmacro __using__(opts) do
    quote do
      @before_compile Loopyard.StateVersion
      @loopyard_state_version unquote(opts)

      @doc false
      def __state_version__, do: Loopyard.StateVersion.declared(@loopyard_state_version)
    end
  end

  defmacro __before_compile__(env) do
    handler? = Module.get_attribute(env.module, :loopyard_state_version)[:handler] == true

    for {name, arity} <- @callbacks, not handler?, written?(env.module, {name, arity}) do
      args = Macro.generate_arguments(arity, __MODULE__)

      quote do
        defoverridable [{unquote(name), unquote(arity)}]

        @impl GenServer
        def unquote(name)(unquote_splicing(args)) do
          Loopyard.Deploy.Trial.run(__MODULE__, unquote(name), unquote(args), fn ->
            super(unquote_splicing(args))
          end)
        end
      end
    end
  end

  # The module's own, not the one `use GenServer` puts there.
  defp written?(module, callback) do
    case Module.get_definition(module, callback) do
      {:v1, :def, meta, _clauses} -> meta[:context] != GenServer
      _ -> false
    end
  end

  @doc false
  def declared(opts) do
    %{
      version: Keyword.fetch!(opts, :version),
      keys: Keyword.fetch!(opts, :keys),
      inner: Map.new(Keyword.get(opts, :inner, [])),
      converts: Keyword.get(opts, :converts, []),
      tables: Keyword.get(opts, :tables, []),
      handler: Keyword.get(opts, :handler, false)
    }
  end

  @doc "What `module` declares, or nil."
  def of(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :__state_version__, 0),
      do:
        Map.merge(
          %{converts: [], tables: [], handler: false, inner: %{}},
          module.__state_version__()
        )
  end

  @doc "Whether `state` has the shape `declared` says."
  def shaped?(%{keys: :any}, _state), do: true
  def shaped?(%{keys: []}, state), do: state == nil or state == %{}

  def shaped?(%{keys: keys} = declared, state) when is_map(state) do
    same_keys?(state, keys) and
      Enum.all?(Map.get(declared, :inner, %{}), fn {key, keys} ->
        not is_map(state[key]) or same_keys?(state[key], keys)
      end)
  end

  def shaped?(_declared, _state), do: false

  defp same_keys?(map, keys), do: Enum.sort(Map.keys(map) -- [:__struct__]) == Enum.sort(keys)
end
