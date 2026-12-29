defmodule Loopyard.Inference.Handoff do
  @moduledoc "Instructions shared by providers when a session resumes or changes accounts."
  # --- prompts Loopyard itself sends around an account move ---

  def drain_prompt(to \\ :account)

  def drain_prompt(:machine) do
    "Loopyard: this conversation is about to continue on another machine. " <>
      "Do not start anything new. In a few lines, note what you were doing, what is finished, " <>
      "and the exact next step, so the work can be picked up from this note."
  end

  def drain_prompt(:account) do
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

  @doc """
  What the agent is told once it runs on another machine: where it is
  now, and that the machine may not have what the old one had. `how` is
  as for `continue_prompt/3`, or `:idle` when nothing was running (said
  with the person's next message).
  """
  def arrival_prompt(how, from, to, was, now, interrupted \\ [], background \\ []) do
    path =
      if was == now,
        do: "Your folder is #{now}, the same path as before.",
        else: "Your folder is now #{now}; it was #{was}, so paths you noted earlier have changed."

    lost =
      case interrupted ++ background do
        [] -> ""
        names -> " These were running there and ended with the move: #{Enum.join(names, "; ")}."
      end

    next =
      case how do
        :drained -> " Then continue from your note above."
        :cut -> " It was stopped part-way: check the state of the work, then continue."
        :between -> " Then carry on with what you were waiting for."
        :idle -> ""
      end

    "Loopyard: you now run on #{to} (you were on #{from}). #{path} " <>
      "The files were copied as they were, and anything that was running there, dev servers too, has ended." <>
      lost <>
      " Tools, runtimes, dependencies, services, environment variables and absolute paths may differ here: " <>
      "before going on, check that what the work needs is present and set up what is missing. " <>
      "If something that worked before fails, the move is a likely cause." <> next
  end

  @doc "What the agent is told when a move to another machine did not happen and it runs where it was."
  def stayed_prompt(to, drained?) do
    "Loopyard: the move to #{to} did not happen, so you are still on the same machine, in the same folder. " <>
      "Nothing was changed." <>
      if(drained?,
        do: " Continue from your note above.",
        else: " Check the state of the work, then continue."
      )
  end

  # --- prompts around an update of the agent's machine (`Loopyard.Agents.Pause`) ---

  @doc "What the agent is told once it runs again after its process was ended under its work."
  def killed_prompt(interrupted, background) do
    cut =
      if interrupted == [],
        do: "",
        else:
          " These were running when it stopped and may be half done: #{Enum.join(interrupted, ", ")}."

    lost =
      if background == [],
        do: "",
        else:
          " These were running in the background and were stopped: " <>
            Enum.join(background, "; ") <> ". Start them again if the work still needs them."

    "Loopyard: your process ended unexpectedly part-way and was started again. The person did " <>
      "not ask for that." <>
      cut <>
      lost <>
      " Check what already finished before repeating anything, above all what cannot be " <>
      "undone or reaches other people, then carry on."
  end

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
