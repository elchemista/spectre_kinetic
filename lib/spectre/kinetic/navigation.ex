defmodule Spectre.Kinetic.Navigation do
  @moduledoc """
  Optional decoder for conversational flow navigation in Spectre 0.5.4.

  Use `navigation: Spectre.Kinetic.Navigation` on Server generation. A control
  must occupy the entire response, either as a bare command or as one AL
  entry. Topic names stay strings. Spectre validates them against the Agent's
  visible destinations when the Server requests the move.

  This decoder works independently of the action catalog and the planner.
  """

  if Code.ensure_loaded?(Spectre.Flow.Navigation.Decoder) do
    @behaviour Spectre.Flow.Navigation.Decoder
  end

  @target ~r/\A(ENTER|RESUME)\s+FLOW\s+([A-Za-z0-9_][A-Za-z0-9_-]{0,254})\z/
  @leave ~r/\ALEAVE\s+FLOW\z/
  @control ~r/\b(?:enter|resume|leave)\s+flow\b|<\/?al\b|\bAL:/i

  @doc """
  Decode a complete model response. Mixed or malformed controls are errors.

      iex> Spectre.Kinetic.Navigation.decode("<al>ENTER FLOW booking</al>")
      {:navigate, {:enter, "booking"}}

      iex> Spectre.Kinetic.Navigation.decode("Dogs are welcome.")
      :reply
  """
  @spec decode(String.t()) ::
          :reply
          | {:navigate, :leave | {:enter | :resume, String.t()}}
          | {:error, :invalid_flow_control}
  def decode(text) when is_binary(text) do
    case SpectreKinetic.extract_al_scan(text) do
      %{entries: []} ->
        if Regex.match?(@control, text), do: control(String.trim(text)), else: :reply

      %{clean_text: "", entries: [%{raw: raw, error: nil}]} ->
        control(String.trim(raw))

      _ ->
        {:error, :invalid_flow_control}
    end
  end

  def decode(_), do: {:error, :invalid_flow_control}

  # Inspect the whole candidate before any loose AL argument extraction.
  # Trailing prose, a second command or business arguments invalidate it.
  defp control(text) do
    case Regex.run(@target, text, capture: :all_but_first) do
      ["ENTER", id] ->
        {:navigate, {:enter, id}}

      ["RESUME", id] ->
        {:navigate, {:resume, id}}

      nil ->
        if Regex.match?(@leave, text),
          do: {:navigate, :leave},
          else: {:error, :invalid_flow_control}
    end
  end
end
