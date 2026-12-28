defmodule Spectre.Kinetic.NavigationTest do
  use ExUnit.Case, async: true

  alias Spectre.Kinetic.Navigation
  doctest Navigation

  test "a single bare or wrapped navigation message preserves the exact ID" do
    for {command, move} <- [
          {"ENTER FLOW booking", {:enter, "booking"}},
          {"RESUME FLOW booking_2", {:resume, "booking_2"}},
          {"ENTER FLOW Lake-Tours", {:enter, "Lake-Tours"}},
          {"LEAVE FLOW", :leave}
        ],
        wrapper <- [
          command,
          "AL: " <> command,
          "<al>\n#{command}\n</al>",
          "```al\n#{command}\n```"
        ] do
      assert {:navigate, ^move} = Navigation.decode(" \n" <> wrapper <> "\n ")
    end

    assert :reply = Navigation.decode("Can I book a trip for eight?")
    assert :reply = Navigation.decode("You can leave the boat at the pier.")
  end

  test "no partial, mixed or action-bearing response can navigate or become a public reply" do
    for text <- [
          "ENTER FLOW",
          "RESUME FLOW",
          "LEAVE FLOW booking",
          "ENTER FLOW ../booking",
          "ENTER FLOW " <> String.duplicate("x", 256),
          "ENTER FLOW booking\nLEAVE FLOW",
          "ENTER FLOW booking passenger=8",
          "Try ENTER FLOW booking",
          "enter flow booking",
          "<al>ENTER FLOW booking",
          "<al>ENTER FLOW booking</al> booked!",
          "Please <al>LEAVE FLOW</al>",
          "<al>LEAVE FLOW</al><al>PING</al>",
          "<al>RESUME FLOW booking</al>\nAL: LEAVE FLOW",
          "<al>PING TARGET=\"booking\"</al>",
          "AL: SEND EMAIL",
          "AL: LEAVE FLOW\nextra",
          "```al\nENTER FLOW booking",
          <<255>>,
          nil
        ] do
      assert {:error, :invalid_flow_control} = Navigation.decode(text)
    end
  end
end

# The standalone package and the Stack adapter still support earlier 0.5.x
# releases. Only the new integration needs the optional navigation contract.
if Code.ensure_loaded?(Spectre.Flow.Navigation.Decoder) do
  defmodule Spectre.Kinetic.NavigationIntegrationTest do
    use ExUnit.Case, async: true
    alias Spectre.Server

    defmodule App do
      use Spectre.Server

      def handle_flow(:unmatched, _, ctx), do: chat(ctx)

      defp chat(ctx),
        do:
          generate(ctx, ctx.navigation.prompt,
            navigation: Spectre.Kinetic.Navigation,
            on_result: :chat
          )

      def handle_result(:chat, {:navigate, move}, ctx), do: navigate(ctx, move)

      def handle_result(:navigate, {:navigated, _}, ctx), do: chat(ctx)

      def handle_result(_, {:error, reason}, ctx), do: respond(ctx, inspect(reason))
      def handle_result(tag, result, ctx), do: super(tag, result, ctx)
    end

    defmodule Model do
      @controls [
        {"Book a boat", "<al>ENTER FLOW booking</al>"},
        {"Dogs?", "ENTER FLOW policies"},
        {"Continue", "AL: RESUME FLOW booking"},
        {"Finish", "LEAVE FLOW"},
        {"Bad ID", "ENTER FLOW unknown"},
        {"Mixed", "<al>ENTER FLOW booking</al><al>PING TARGET=\"x\"</al>"}
      ]

      def complete(prompt, _) do
        cond do
          prompt =~ "Loop" -> {:ok, "ENTER FLOW booking"}
          prompt =~ ~s("choices":[]) -> answer(prompt)
          true -> {:ok, control(prompt)}
        end
      end

      defp control(prompt) do
        Enum.find_value(@controls, "Hello!", fn {input, output} ->
          if prompt =~ input, do: output
        end)
      end

      defp answer("booking " <> _), do: {:ok, "Which date?"}
      defp answer("policies " <> _), do: {:ok, "Dogs are welcome."}
      defp answer("chat " <> _), do: {:ok, "Anything else?"}
    end

    defmodule Agent do
      use Spectre.Agent, server: App, stack: SpectreKinetic.StackContractStack
      model(Model)
      router(strategies: [:regex], semantic_cache?: false)

      flow :booking, navigation: [description: "Reservations", prompt: :booking] do
        on(:availability)
      end

      flow :policies, navigation: [description: "Pets", prompt: :policies, mode: :push] do
        on(:pets)
      end
    end

    @tag :tmp_dir
    test "an installed planner gets no proposals when controls change topics", %{tmp_dir: dir} do
      for prompt <- ~w(chat booking policies) do
        File.write!(
          Path.join(dir, prompt <> ".text.heex"),
          "#{prompt} <%= JSON.encode!(@navigation) %> <%= Spectre.Prompt.data(@input.text) %>"
        )
      end

      pid = start_supervised!({Server, agent: Agent, prompt_root: dir, consumer: self()})

      for {input, reply, active, stack} <- [
            {"Hello", "Hello!", :chat, []},
            {"Book a boat", "Which date?", :booking, [:chat]},
            {"Dogs?", "Dogs are welcome.", :policies, [:chat, :booking]},
            {"Continue", "Which date?", :booking, [:chat]},
            {"Finish", "Anything else?", :chat, []},
            {"Bad ID", ":unavailable_flow", :chat, []},
            {"Mixed", ":invalid_flow_control", :chat, []},
            {"Loop", ":navigation_limit", :booking, [:chat]}
          ] do
        {:ok, id} = Server.input(pid, input)
        assert_receive {Server, ^pid, {:response, ^id, ^reply, _}}, 3000
        status = Server.status(pid)
        assert status.navigation == %{active: active, suspended: stack}
        assert status.operations == %{}
        assert status.pending == []
      end

      refute_receive {Server, ^pid, {:response, _, _, _}}
    end
  end
end
