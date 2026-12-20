defmodule LoopyardKernel.Contract do
  @moduledoc """
  Everything a kernel and its server say to each other: the Tether
  protocol `"loopyard.kernel"`, version 1. Both ends use this module, the
  kernel's handler (`LoopyardKernel.Link.Handler`) and the server's
  (`Loopyard.KernelLink`), so the contract is written once.

  The kernel dials, over TLS 1.3, each end known by its key as on the
  machine link: the kernel holds the server to its pin inside the
  handshake, and the server looks the machine's key up among its machines.
  Its Tether hello is `%{}`: who it is, is its key.

  ## Kernel to server

    * call `{:hello, about, running, state}`: what the kernel is
      (`about/0`'s map: its build, OTP, ERTS, Elixir, arch, OS), the bundle
      it runs (a hash, or nil) and how it got there:

        * `:first_boot`: nothing on disk yet
        * `:good`: running the bundle it last took for good
        * `:trial`: running one on trial, not yet taken for good
        * `{:rolled_back, from, reason}`: went back from bundle `from`

      Answered with one of:

        * `:keep`: go on with what you run
        * `{:run, offer}`: run this bundle (`offer?/1`): its hash, size and
          parts, its name and what it needs to run. A bundle that failed
          here before is refused without being fetched
        * `{:retry, offer}`: run it even though it failed here before (an
          owner said to)
        * `{:refused, :needs_remote_access}`: through the relay, which is
          not paid for. Let go after it

    * call `{:part, hash, n}`: part `n` (from 0) of a bundle offered,
      `part_bytes/0` each, the last shorter. Answered `{:part, n, bytes}`,
      or `:no_such_part`. The kernel asks for one at a time, so it never
      holds more than one in flight, and a fetch cut off resumes from the
      last whole part on disk.

    * cast `{:progress, event}`, so the server can show what the machine
      is doing (`event?/1`):

        * `{:fetching, hash, have, of}`: `have` of `of` parts on disk
        * `{:verifying, hash}`, `{:loading, hash}`
        * `{:trial, hash}`: started, and on trial until the server says good
        * `{:good, hash}`: taken for good
        * `{:rolled_back, from, to, reason}`: went back from `from` to `to`
          (nil when there was nothing to go back to)
        * `{:refused, hash, why, reason}`: not run; `why` is
          `:wrong_runtime`, `:hash_mismatch` or `:already_failed`

  ## Server to kernel

    * cast `{:good, hash}`: the bundle on trial is the good one: its runner
      reached the server on the machine link (`Loopyard.Wire`)
    * cast `:ask_again`: say hello again (the server has another bundle)

  A message no clause matches is not understood and dropped, on both
  sides. Every field is bounded here; a handler takes a message only when
  its guards hold and the checks no guard can make (`hash?/1`, valid
  UTF-8, the items of a map) pass.

  Changing a message's meaning or shape adds a version to `versions/0`;
  adding one moves nothing (an older side does not understand it).
  """

  @doc "The name both ends give Tether as `protocol:`, and the relay's ALPN."
  def protocol, do: "loopyard.kernel"

  @doc "The versions of the contract both ends speak."
  def versions, do: [1]

  @doc "The size of a part of a bundle."
  def part_bytes, do: 262_144

  @doc "The largest frame either end reads: a part and its envelope."
  def max_frame_bytes, do: 393_216

  @doc "The largest bundle: 1,024 parts."
  def max_bundle_bytes, do: 1_024 * part_bytes()

  @doc "The largest number of parts."
  def max_parts, do: 1_024

  # A bundle's hash: SHA-256, 64 lowercase hex digits (`hash?/1`).
  defguard hash(v) when is_binary(v) and byte_size(v) == 64
  defguard maybe_hash(v) when is_nil(v) or hash(v)
  # A reason, in words: up to 1 KB of UTF-8 (`String.valid?/1`).
  defguard reason(v) when is_binary(v) and byte_size(v) <= 1_024
  defguard part(v) when is_integer(v) and v >= 0 and v < 1_024
  defguard parts(v) when is_integer(v) and v >= 0 and v <= 1_024

  @refusals [:wrong_runtime, :hash_mismatch, :already_failed]
  defguard why(v) when v in @refusals

  @about ~w(build otp erts elixir arch os)
  @needs ~w(contract otp elixir build)

  @doc "Whether `v` is a bundle's hash: 64 lowercase hex digits."
  def hash?(v) when hash(v), do: v =~ ~r/\A[0-9a-f]{64}\z/
  def hash?(_), do: false

  @doc "The kernel's Tether hello: nothing (it is known by its key)."
  def hello?(hello), do: hello == %{}

  @doc "What a kernel says it is: exactly these keys, each a short line of text."
  def about?(about) when is_map(about) and map_size(about) == length(@about),
    do: Enum.all?(@about, &short?(about[&1]))

  def about?(_), do: false

  @doc "How a kernel came to run what it runs."
  def state?(state) when state in [:first_boot, :good, :trial], do: true

  def state?({:rolled_back, from, why}) when hash(from) and reason(why),
    do: hash?(from) and String.valid?(why)

  def state?(_), do: false

  @doc "What the server offers to run."
  def offer?(
        %{
          "hash" => hash,
          "size" => size,
          "parts" => parts,
          "name" => name,
          "needs" => needs
        } = offer
      )
      when map_size(offer) == 5 and is_integer(size) and size > 0 and parts(parts) and
             is_map(needs) and map_size(needs) == length(@needs) do
    hash?(hash) and size <= max_bundle_bytes() and
      parts == div(size + part_bytes() - 1, part_bytes()) and short?(name) and
      needs?(needs)
  end

  def offer?(_), do: false

  defp needs?(needs) do
    Enum.all?(@needs, fn
      "contract" -> is_integer(needs["contract"]) and needs["contract"] in 1..1_000
      key -> short?(needs[key])
    end)
  end

  @doc "A progress event a kernel says."
  def event?({:fetching, hash, have, of}) when hash(hash) and parts(have) and parts(of),
    do: hash?(hash) and have <= of

  def event?({step, hash}) when step in [:verifying, :loading, :trial, :good] and hash(hash),
    do: hash?(hash)

  def event?({:rolled_back, from, to, why}) when hash(from) and maybe_hash(to) and reason(why),
    do: hash?(from) and (is_nil(to) or hash?(to)) and String.valid?(why)

  def event?({:refused, hash, why, reason}) when hash(hash) and why(why) and reason(reason),
    do: hash?(hash) and String.valid?(reason)

  def event?(_), do: false

  # A short line of text: up to 128 bytes of printable UTF-8.
  defp short?(v) when is_binary(v) and byte_size(v) in 1..128,
    do: String.valid?(v) and String.printable?(v) and not String.contains?(v, ["\n", "\r"])

  defp short?(_), do: false
end
