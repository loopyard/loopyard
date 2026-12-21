defmodule Keel.Contract do
  @moduledoc """
  Everything a kernel and its mothership say to each other, version 1.
  Both ends use this module (`Keel.Node.Handler`, `Keel.Mothership`), so
  the contract is written once. The Tether protocol name is the host's
  (`protocol:`); the messages are these.

  The kernel dials. How each end proves who it is (TLS options, a pinned
  key, a certificate looked up by the mothership) is the host's; Keel's
  hello says nothing (`%{}`): who a kernel is, is how it connected.

  ## Kernel to mothership

    * call `{:hello, about, running, state}`: what the kernel is
      (`Keel.about/1`: its build, OTP, ERTS, Elixir, arch, OS), the bundle
      it runs (a hash, or nil) and how it got there:

        * `:first_boot`: nothing run yet
        * `:good`: running the bundle it last took for good (or the one it
          was shipped with)
        * `:trial`: running one on trial, not yet taken for good
        * `{:rolled_back, from, reason}`: went back from bundle `from`

      Answered with one of:

        * `:keep`: go on with what you run
        * `{:run, offer}`: run this bundle (`offer?/1`). One that failed
          there before is declined without being fetched
        * `{:retry, offer}`: run it though it failed there before
        * `{:refused, reason}`: this mothership serves this kernel nothing
          now (a short text); the kernel tries its next way, if it has one

    * call `{:part, hash, n}`: part `n` (from 0) of a bundle offered,
      `part_bytes/0` each, the last shorter. Answered `{:part, n, bytes}`,
      or `:no_such_part`. One at a time: a fetch cut off resumes from the
      last whole part on disk.

    * cast `{:progress, event}` (`event?/1`):

        * `{:fetching, hash, have, of}`: `have` of `of` parts on disk
        * `{:verifying, hash}`, `{:loading, hash}`
        * `{:waiting, hash}`: fetched and checked, waiting for the host to
          say it may switch (its idle rule)
        * `{:trial, hash}`: started, on trial until the mothership says good
        * `{:good, hash}`: taken for good
        * `{:rolled_back, from, to, reason}`: went back from `from` to `to`
          (nil when there was nothing to go back to)
        * `{:refused, hash, why, reason}`: not run; `why` is
          `:wrong_runtime`, `:hash_mismatch` or `:already_failed`

  ## Mothership to kernel

    * cast `{:good, hash}`: the bundle on trial is the good one
    * cast `{:now, hash}`: switch to this fetched bundle now, though the
      host's idle rule says not yet
    * cast `:ask_again`: say hello again

  A message no clause matches is not understood and dropped, on both
  sides. Every field is bounded here.

  Changing a message's meaning or shape adds a version to `versions/0`;
  adding one moves nothing (an older side does not understand it).
  """

  @doc "The versions of the contract both ends speak."
  def versions, do: [1]

  @doc "The size of a part of a bundle."
  def part_bytes, do: Keel.Transfer.part_bytes()

  @doc "The largest frame either end reads: a part and its envelope."
  def max_frame_bytes, do: 393_216

  @doc "The largest number of parts."
  def max_parts, do: 1_024

  @doc "The largest bundle: `max_parts/0` parts."
  def max_bundle_bytes, do: max_parts() * part_bytes()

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

  @doc "A kernel's Tether hello: nothing (it is known by how it connected)."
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

  @doc "What a mothership offers to run."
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

  @doc "A mothership's refusal: a short line of text."
  def refusal?(reason), do: short?(reason)

  defp needs?(needs) do
    Enum.all?(@needs, fn
      "contract" -> is_integer(needs["contract"]) and needs["contract"] in 1..1_000
      key -> short?(needs[key])
    end)
  end

  @doc "A progress event a kernel says."
  def event?({:fetching, hash, have, of}) when hash(hash) and parts(have) and parts(of),
    do: hash?(hash) and have <= of

  def event?({step, hash})
      when step in [:verifying, :loading, :waiting, :trial, :good] and hash(hash),
      do: hash?(hash)

  def event?({:rolled_back, from, to, why}) when hash(from) and maybe_hash(to) and reason(why),
    do: hash?(from) and (is_nil(to) or hash?(to)) and String.valid?(why)

  def event?({:refused, hash, why, reason}) when hash(hash) and why(why) and reason(reason),
    do: hash?(hash) and String.valid?(reason)

  def event?(_), do: false

  @doc "A short line of text: up to 128 bytes of printable UTF-8, one line."
  def short?(v) when is_binary(v) and byte_size(v) in 1..128,
    do: String.valid?(v) and String.printable?(v) and not String.contains?(v, ["\n", "\r"])

  def short?(_), do: false
end
