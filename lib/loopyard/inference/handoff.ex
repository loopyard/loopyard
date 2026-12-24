defmodule Loopyard.Inference.Handoff do
  @moduledoc "Instructions shared by providers when a session resumes or changes accounts."
  # --- prompts Loopyard itself sends around an account move ---

  def drain_prompt do
    "Loopyard: this conversation is about to continue on a different account. " <>
      "Do not start anything new. In a few lines, note what you were doing, what is finished, " <>
      "and the exact next step, so the work can be picked up from this note."
  end

  @doc "What the agent is told when the limit it waited for has reset."
  def resume_prompt,
    do:
      "Loopyard: your plan's limit has reset, so this conversation can go on now. " <>
        "Carry on from where you stopped."

  @doc """
  What the agent is told once it is running on the other account. `how` is how the
  move found it: `:drained` (it left a note), `:cut` (stopped mid-turn, no
  note), `:refused` (its last turn was refused at the old account's limit) or
  `:between` (between turns, with work still going in the background).
  """
  def continue_prompt(how, interrupted, background) do
    cut =
      case interrupted do
        [] ->
          ""

        names ->
          " These were running when it stopped and may be half done: #{Enum.join(names, ", ")}."
      end

    lost =
      case background do
        [] ->
          ""

        names ->
          " These were running in the background and were stopped before they finished: " <>
            Enum.join(names, "; ") <> ". Start them again if the work still needs them."
      end

    case how do
      :drained ->
        "Loopyard: you are now on a different account." <>
          cut <> lost <> " Continue from your note above."

      :cut ->
        "Loopyard: this conversation was stopped part-way and is now on a different account." <>
          cut <> lost <> " Check the state of the work first, then continue."

      :refused ->
        "Loopyard: your last turn was refused because the account had reached its plan limit. " <>
          "This conversation is now on a different account with room." <>
          lost <> " Answer the last message now, as you would have."

      :between ->
        "Loopyard: this conversation is now on a different account. It was between turns." <>
          lost <> " Then carry on with what you were waiting for."
    end
  end

  # --- prompts around an update of the agent's machine (`Loopyard.Agents.Pause`) ---

  @doc "What a working agent is asked before its machine is updated."
  def update_drain_prompt do
    "Loopyard: this machine is about to be updated. This conversation carries on right after, " <>
      "here, with you, on the same account. Do not start anything new. Let what is nearly done " <>
      "finish and stop anything else still running. In a few lines, note what you were doing, " <>
      "what is finished, and the exact next step, so you can pick up from this note."
  end

  @doc """
  What the agent is told once it is running again after the update. `how`:
  `:noted` (it left a note), `:cut` (stopped as it was, no note) or
  `:between` (between turns, with work still going in the background).
  `resume` is how its stopped sub-agents go on, in its coding agent's own
  words (`Loopyard.Inference.Tasks.resume_words/2`), or nil.
  """
  def update_continue_prompt(how, interrupted, background, resume \\ nil) do
    cut =
      case interrupted do
        [] ->
          ""

        names ->
          " These were running when it stopped and may be half done: #{Enum.join(names, ", ")}."
      end

    lost =
      case background do
        [] ->
          ""

        names ->
          " These were running in the background and were stopped: " <>
            Enum.join(names, "; ") <> ". Start them again if the work still needs them."
      end

    lost = if resume, do: lost <> " " <> resume, else: lost

    case how do
      :noted ->
        "Loopyard: the update is done." <> cut <> lost <> " Carry on from your note above."

      :cut ->
        "Loopyard: this conversation was stopped part-way for an update of its machine, " <>
          "which is done." <> cut <> lost <> " Check the state of the work first, then carry on."

      _ ->
        "Loopyard: this machine was updated while you were between turns." <>
          lost <> " Then carry on with what you were waiting for."
    end
  end

  def rebuild_prompt(record) do
    "Loopyard: the earlier session could not be resumed directly, so this is a new session. " <>
      "What follows is Loopyard's record of the conversation so far. Read it, check the state of " <>
      "the work in this folder, and continue from where it left off.\n\n" <> record
  end
end
