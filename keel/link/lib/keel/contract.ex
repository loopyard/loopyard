defmodule Keel.Contract do
  @moduledoc """
  Everything a node and its mothership say to each other, version 2. Both
  ends use this module (`Keel.Link.Handler`, `Keel.Mothership`), so the
  contract is written once. The Tether protocol name is the host's
  (`protocol:`); the messages are these.

  The node dials. How each end proves who it is (TLS options, a pinned
  key, a certificate looked up by the mothership) is the host's; Keel's
  hello says nothing (`%{}`): who a node is, is how it connected.

  A stack is named by its hash (`Keel.stack_id/1`), a layer by its own.

  ## Node to mothership

    * call `{:hello, about, running, state}`: what the node is
      (`Keel.about/1`: its boot layer's build, OTP, ERTS, Elixir, arch,
      OS), the stack it runs (a hash, or nil) and how it got there:

        * `:first_boot`: nothing run yet
        * `:good`: running the stack it last took for good (or the one its
          program carries)
        * `:trial`: running one not yet called good
        * `{:rolled_back, from, reason}`: went back from stack `from`

      Answered with one of:

        * `:keep`: go on with what you run
        * `{:run, offer}`: run this stack (`offer?/1`). One that failed
          there before is declined without being fetched
        * `{:retry, offer}`: run it though it failed there before
        * `{:refused, reason}`: this mothership serves this node nothing
          now (a short text); the node tries its next way, if it has one

    * call `{:part, hash, n}`: part `n` (from 0) of a layer offered,
      `part_bytes/0` each, the last shorter. Answered `{:part, n, bytes}`,
      or `:no_such_part`. One at a time: a fetch cut off resumes from the
      last whole part on disk.

    * cast `{:progress, event}` (`event?/1`), of a stack:

        * `{:fetching, id, have, of}`: `have` of `of` parts on disk, of the
          layers it did not have
        * `{:verifying, id}`, `{:loading, id}`
        * `{:waiting, id}`: fetched and checked, waiting because a switch
          would cut something off; then `{:waiting, id, what}`, in words
        * `{:trial, id}`: started, on trial until the mothership says good
        * `{:good, id}`: taken for good
        * `{:migrated, id, text}`: state on disk changed format for it
        * `{:undone, id, text}`: that was put back as it was
        * `{:rolled_back, from, to, reason}`: went back from `from` to `to`
          (nil when there was nothing to go back to)
        * `{:refused, id, why, reason}`: not run; `why` is
          `:wrong_runtime`, `:hash_mismatch` or `:already_failed`
        * `{:state, text}`: the format versions of the state it keeps

  ## Mothership to node

    * cast `{:good, id}`: the stack on trial is the good one
    * cast `{:now, id}`: switch to this waiting stack now, whatever that
      cuts off
    * cast `:ask_again`: say hello again

  A message no clause matches is not understood and dropped, on both
  sides. Every field is bounded here.

  Changing a message's meaning or shape adds a version to `versions/0`;
  adding one moves nothing (an older side does not understand it).

  Version 1 offered a single bundle, to a kernel that carried the link
  itself. Its hello and steps are the same, so it is still heard; its
  build is never the one a stack is cut for, so it is told to keep what it
  runs until its program is replaced.
  """

  @doc "The versions of the contract both ends speak."
  def versions, do: [2, 1]

  @doc "The size of a part of a bundle."
  def part_bytes, do: Keel.Transfer.part_bytes()

  @doc "The largest frame either end reads: a part and its envelope."
  def max_frame_bytes, do: 393_216

  @doc "The largest number of parts."
  def max_parts, do: 1_024

  @doc "The largest layer: `max_parts/0` parts."
  def max_layer_bytes, do: max_parts() * part_bytes()

  @doc "The most layers a stack has."
  def max_layers, do: 16

  # A hash: SHA-256, 64 lowercase hex digits (`Keel.hash?/1`).
  defguard hash(v) when is_binary(v) and byte_size(v) == 64
  defguard maybe_hash(v) when is_nil(v) or hash(v)
  # A reason, in words: up to 1 KB of UTF-8 (`String.valid?/1`).
  defguard reason(v) when is_binary(v) and byte_size(v) <= 1_024
  defguard part(v) when is_integer(v) and v >= 0 and v < 1_024
  defguard parts(v) when is_integer(v) and v >= 0 and v <= 16_384

  @refusals [:wrong_runtime, :hash_mismatch, :already_failed]
  defguard why(v) when v in @refusals

  @about ~w(build otp erts elixir arch os)
  @needs ~w(otp elixir build on)

  @doc "A node's Tether hello: nothing (it is known by how it connected)."
  def hello?(hello), do: hello == %{}

  @doc "What a node says it is: exactly these keys, each a short line of text."
  def about?(about) when is_map(about) and map_size(about) == length(@about),
    do: Enum.all?(@about, &short?(about[&1]))

  def about?(_), do: false

  @doc "How a node came to run what it runs."
  def state?(state) when state in [:first_boot, :good, :trial], do: true

  def state?({:rolled_back, from, why}) when hash(from) and reason(why),
    do: Keel.hash?(from) and String.valid?(why)

  def state?(_), do: false

  @doc "What a mothership offers to run: a stack, by name, and each of its layers, lowest first."
  def offer?(%{"hash" => id, "name" => name, "layers" => layers} = offer)
      when map_size(offer) == 3 and is_list(layers) and length(layers) in 1..16 do
    Enum.all?(layers, &layer?/1) and short?(name) and
      Keel.stack_id(Enum.map(layers, & &1["hash"])) == id
  end

  def offer?(_), do: false

  @doc "One layer of an offer."
  def layer?(
        %{"hash" => hash, "size" => size, "parts" => parts, "name" => name, "needs" => needs} =
          layer
      )
      when map_size(layer) == 5 and is_integer(size) and size > 0 and parts(parts) and
             is_map(needs) and map_size(needs) == length(@needs) do
    Keel.hash?(hash) and size <= max_layer_bytes() and
      parts == div(size + part_bytes() - 1, part_bytes()) and short?(name) and
      Enum.all?(@needs, &short?(needs[&1]))
  end

  def layer?(_), do: false

  @doc "A mothership's refusal: a short line of text."
  def refusal?(reason), do: short?(reason)

  @doc "A step a node says."
  def event?({:fetching, hash, have, of}) when hash(hash) and parts(have) and parts(of),
    do: Keel.hash?(hash) and have <= of

  def event?({step, hash})
      when step in [:verifying, :loading, :waiting, :trial, :good] and hash(hash),
      do: Keel.hash?(hash)

  def event?({step, id, text}) when step in [:waiting, :migrated, :undone] and hash(id),
    do: Keel.hash?(id) and reason(text) and String.valid?(text)

  def event?({:state, text}), do: short?(text)

  def event?({:rolled_back, from, to, why}) when hash(from) and maybe_hash(to) and reason(why),
    do: Keel.hash?(from) and (is_nil(to) or Keel.hash?(to)) and String.valid?(why)

  def event?({:refused, hash, why, reason}) when hash(hash) and why(why) and reason(reason),
    do: Keel.hash?(hash) and String.valid?(reason)

  def event?(_), do: false

  @doc "A short line of text: up to 128 bytes of printable UTF-8, one line."
  def short?(v) when is_binary(v) and byte_size(v) in 1..128,
    do: String.valid?(v) and String.printable?(v) and not String.contains?(v, ["\n", "\r"])

  def short?(_), do: false
end
