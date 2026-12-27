defmodule Keel.Mothership do
  @moduledoc """
  The mothership's side of `Keel.Contract`: a Tether handler that answers
  each kernel's hello with the stack to run, serves its parts, and keeps
  what each kernel says in a `Keel.Mothership.Book`.

      {:ok, _} = Keel.Mothership.Book.start_link(name: MyApp.Kernels,
                   healthy?: fn _id, _hash -> true end)

      Tether.Listener.start_link(
        Keel.Mothership.listener(
          [transport: :tls, port: 7000, socket: [...]],
          protocol: "thing.kernel",
          book: MyApp.Kernels,
          authenticate: fn _hello, identity -> {:ok, id_of(identity)} end,
          offer: fn _peer -> Keel.Bundle.read(["/opt/thing/1-link.layer", "/opt/thing/2-app.layer"]) end))

  Options of `listener/2`:

    * `protocol:` (required) the Tether protocol name
    * `book:` (required) the `Keel.Mothership.Book` that keeps the kernels
    * `authenticate:` (required) `fn hello, identity -> {:ok, id} |
      {:ok, id, assigns} | {:error, reason}`, as Tether's: who this kernel
      is. Called only for a hello that is Keel's (`%{}`)
    * `offer:` `fn peer -> stack | nil`, the stack this kernel is to run
      (`Keel.Bundle.read/1`'s map); nil to say keep
    * `served?:` `fn peer -> true | {:refused, text}`, whether this kernel
      may have code at all now (asked at every hello and every part)

  Everything a kernel sends is checked against the contract before it is
  looked at, and parts are served only of the layers offered to it now.
  """
  @behaviour Tether.Handler

  import Keel.Contract

  alias Keel.Mothership.Book

  @doc """
  Tether listener options for a mothership: `tether` (transport, address,
  TLS and limits, as `Tether.Listener` takes them) and Keel's (above).
  """
  def listener(tether, opts) do
    keel = %{
      book: Keyword.fetch!(opts, :book),
      offer: Keyword.get(opts, :offer, fn _ -> nil end),
      served: Keyword.get(opts, :served?, fn _ -> true end)
    }

    authenticate = Keyword.fetch!(opts, :authenticate)
    Code.ensure_loaded!(__MODULE__)

    tether ++
      [
        protocol: Keyword.fetch!(opts, :protocol),
        versions: versions(),
        handler: __MODULE__,
        max_frame_bytes: max_frame_bytes(),
        authenticate: fn hello, identity ->
          with true <- hello?(hello) || {:error, :not_a_kernel},
               ok when elem(ok, 0) == :ok <- authenticate.(hello, identity) do
            case ok do
              {:ok, id} -> {:ok, id, %{keel: keel}}
              {:ok, id, assigns} -> {:ok, id, Map.put(assigns, :keel, keel)}
            end
          end
        end
      ]
  end

  @doc "Ask a kernel to say hello again, to be offered what it is to run now."
  def ask_again(book, id) do
    case Book.get(book, id) do
      %{pid: pid} when is_pid(pid) -> Tether.cast(pid, :ask_again)
      _ -> {:error, :not_linked}
    end
  end

  @doc """
  Offer a kernel the stack `hash` again though it failed there before
  (`{:retry, offer}` at its hello, asked now).
  """
  def retry(book, id, hash) do
    Book.retry(book, id, hash)
    ask_again(book, id)
  end

  @doc "Tell a kernel waiting to switch to `hash` (its idle rule says not yet) to switch now."
  def now(book, id, hash) do
    case Book.get(book, id) do
      %{pid: pid} when is_pid(pid) -> Tether.cast(pid, {:now, hash})
      _ -> {:error, :not_linked}
    end
  end

  # --- what a kernel says (`Tether.Handler`) ---

  @impl true
  def handle_call({:hello, about, running, state}, peer) when maybe_hash(running) do
    if about?(about) and state?(state) and (running == nil or Keel.hash?(running)),
      do: hello(peer, about, running, state),
      else: :not_understood
  end

  def handle_call({:part, hash, n}, peer) when hash(hash) and part(n) do
    with true <- served(peer) == true,
         %{} = stack <- offer(peer),
         {:ok, bin} <- Keel.Bundle.part(stack, hash, n) do
      {:part, n, bin}
    else
      _ -> :no_such_part
    end
  end

  @impl true
  def handle_cast({:progress, event}, peer) do
    if event?(event), do: Book.progress(peer.assigns.keel.book, peer.id, event)
    :ok
  end

  defp hello(peer, about, running, state) do
    keel = peer.assigns.keel
    Book.checked_in(keel.book, peer.id, peer.pid, peer.assigns, about, running, state)

    case served(peer) do
      true ->
        case offer(peer) do
          nil ->
            :keep

          %{hash: ^running} ->
            :keep

          stack ->
            cond do
              # Cut for another boot layer: offered, it would only be
              # refused. Such a node's program needs replacing, which is
              # the host's to do.
              Keel.Bundle.cannot_run(stack, about) ->
                :keep

              Book.retried?(keel.book, peer.id, stack.hash) ->
                {:retry, Keel.Bundle.offer(stack)}

              true ->
                {:run, Keel.Bundle.offer(stack)}
            end
        end

      {:refused, text} ->
        {:refused, if(short?(text), do: text, else: "refused")}
    end
  end

  defp served(peer) do
    peer.assigns.keel.served.(peer)
  rescue
    _ -> {:refused, "refused"}
  end

  defp offer(peer) do
    peer.assigns.keel.offer.(peer)
  rescue
    _ -> nil
  end
end
