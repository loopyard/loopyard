defmodule Loopyard.Inference.Protocol do
  @moduledoc """
  Durable messages for the conversation log. Wire codecs convert these
  at the runner boundary, including resends of unacknowledged input.
  The matching fold of incoming events is Loopyard.Inference.Reader.
  """

  @doc """
  A message from the person. `files` are what `Loopyard.Attachments.fit/3`
  gives: a picture (`%{media_type:, data:}`, base64), a PDF (the same with a
  `name`), or a file of text (`%{text:, name:}`). `saved` is where each was
  kept on the agent's machine, in the same order (`Loopyard.Uploads`), said
  to the agent after them. A file that is only saved (`%{file: bytes}`) is in
  the message by its path alone; it comes after the others. A picture with
  an `about` is one the message is about (`Loopyard.Inference.About`).
  """
  def user(text, files \\ [], saved \\ []) do
    # What the message is about (a picture of the conversation the person
    # opened) comes last, each after the line that says so: past the note,
    # which names the files before it.
    {about, files} = Enum.split_with(files, &Loopyard.Inference.About.about?/1)

    about =
      Enum.flat_map(about, fn %{media_type: type, data: data, about: what} ->
        [
          Loopyard.Inference.About.note(what),
          %{
            "type" => "image",
            "source" => %{"type" => "base64", "media_type" => type, "data" => data}
          }
        ]
      end)

    blocks =
      for file <- files, not Loopyard.Attachments.saved_only?(file) do
        case file do
          %{text: body, name: name} ->
            %{
              "type" => "document",
              "title" => name,
              "source" => %{"type" => "text", "media_type" => "text/plain", "data" => body}
            }

          %{media_type: "application/pdf" = type, data: data} ->
            %{
              "type" => "document",
              "title" => file[:name] || "document.pdf",
              "source" => %{"type" => "base64", "media_type" => type, "data" => data}
            }

          %{media_type: type, data: data} ->
            %{
              "type" => "image",
              "source" => %{"type" => "base64", "media_type" => type, "data" => data}
            }
        end
      end

    text =
      if text == "" and blocks ++ about != [],
        do: [],
        else: [%{"type" => "text", "text" => text}]

    blocks = blocks ++ Loopyard.Uploads.note(saved) ++ about

    %{
      "type" => "user",
      "message" => %{"role" => "user", "content" => text ++ blocks},
      "parent_tool_use_id" => nil
    }
  end

  @doc """
  What the agent is told, with the next message, after a rewind (`scope` as
  `Agents.rewind_scope/2` gives it): what was taken back, and what was done
  after it that is still so, so it does not take the code to be as it last
  saw it.
  """
  def rewind_note(nil), do: nil

  def rewind_note(scope) do
    said = scope.text |> String.trim() |> String.slice(0, 120)

    files =
      case scope.files do
        [] ->
          ""

        files ->
          shown = Enum.take(files, 25)
          more = length(files) - length(shown)

          " These files were edited after that point and the edits are still on disk, so they may not be as you remember them: " <>
            Enum.join(shown, ", ") <> if(more > 0, do: " (and #{more} more).", else: ".")
      end

    commands =
      if scope.commands > 0,
        do:
          " #{scope.commands} command#{if scope.commands == 1, do: "", else: "s"} were run after it too, and what they did was not undone.",
        else: ""

    check =
      if files != "" or commands != "",
        do: " Check the current state of anything you rely on before you go on.",
        else: ""

    "Loopyard: the person rewound this conversation to just before their message \"#{said}\". " <>
      "That message and everything after it were removed, and you are continuing from here." <>
      files <> commands <> check
  end

  @doc "A request to the CLI itself (`initialize`, `interrupt`, `set_model`, `get_context_usage`)."
  def request(subtype, fields \\ %{}) do
    id = "ly_" <> Loopyard.new_id()

    {id,
     %{
       "type" => "control_request",
       "request_id" => id,
       "request" => Map.put(fields, "subtype", subtype)
     }}
  end

  @doc "Let a tool call the CLI asked about go ahead, with this input."
  def allow(request_id, input),
    do: respond(request_id, %{"behavior" => "allow", "updatedInput" => input})

  @doc "The answer sent for a question the person left blank among others."
  def unanswered,
    do: "Not answered: use your own judgement here, or ask again if it matters."

  @doc "What the agent hears when the person answers its question with a message instead."
  def replied,
    do:
      "Replied in a message instead of picking answers. Their message follows: read it as the reply to these questions."

  @doc "Refuse a tool call the CLI asked about."
  def deny(request_id, message),
    do: respond(request_id, %{"behavior" => "deny", "message" => message})

  @doc "Tell the CLI a request of its own is one Loopyard does not handle."
  def unsupported(request_id) do
    %{
      "type" => "control_response",
      "response" => %{
        "subtype" => "error",
        "request_id" => request_id,
        "error" => "Loopyard does not handle this request."
      }
    }
  end

  defp respond(request_id, response) do
    %{
      "type" => "control_response",
      "response" => %{"subtype" => "success", "request_id" => request_id, "response" => response}
    }
  end

  @doc "One line for the process's stdin."
  defdelegate line(message), to: Loopyard.Inference.StreamJSON, as: :encode
end
