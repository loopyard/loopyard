defmodule Loopyard.Inference.About do
  @moduledoc """
  What the person was looking at when they wrote a message, said to the
  agent with it. A message written at a picture of the conversation (opened to
  reply to) carries that picture again, after a line that says it
  is the one they mean, so "make this one darker" needs no "the third
  screenshot". The line is for the agent; the page shows the picture beside
  the words instead (`Loopyard.Inference.Reader`).

  A fitted file (`Loopyard.Attachments.fit/3`) is about something when it has
  an `about` (`%{"picture" => sha}`). Shaped so another kind of thing looked
  at (a page of a dev server, by its address) is said the same way.
  """

  @mark "[Loopyard: the person is looking at"

  @doc "The line before the thing itself, in a message's content."
  def note(%{"picture" => _sha}),
    do: %{
      "type" => "text",
      "text" =>
        @mark <>
          " the picture below, one from earlier in this conversation that they opened to " <>
          "reply to. What they say in this message is about this picture.]"
    }

  @doc "Whether a piece of text is such a line."
  def note?(text), do: is_binary(text) and String.starts_with?(text, @mark)

  @doc """
  One of an agent's pictures (`sha`, an artifact) as what a message is
  about: fitted as any picture sent (`Loopyard.Images`), with its `about`.
  """
  def picture(agent_id, sha) do
    with {:ok, path, type} <- Loopyard.Artifacts.find(agent_id, sha),
         true <- Loopyard.Artifacts.image?(type),
         {:ok, image} <- Loopyard.Images.fit(path, type) do
      {:ok, Map.put(image, :about, %{"picture" => sha})}
    else
      _ -> :error
    end
  end

  @doc "Whether a fitted file is what a message is about, not a file given with it."
  def about?(file), do: is_map(file) and is_map(file[:about])
end
