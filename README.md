# Spectre Kinetic

Kinetic parses Action Language and prepares structured action proposals.
Its standalone runtime handles registries, retrieval and classifier pipelines.
Applications can also install the optional adapter in Spectre core 0.5.

[Standalone guide](docs/STANDALONE.md) · [Documentation index](docs/INDEX.md)

For the [navigation decoder in 0.2.2](#conversational-flow-navigation), use
Spectre 0.5.4 from Hex and the Kinetic 0.2.2 checkout. The installation
examples below use the Kinetic 0.2.2 tag.

## Standalone installation

Add Kinetic from the GitHub tag `0.2.2` to your dependencies.

```elixir
{:spectre_kinetic, github: "elchemista/spectre_kinetic", tag: "0.2.2"}
```

Parse Action Language directly from your application.

```elixir
%{args: %{"TO" => "dev@example.com", "BODY" => "Hello"}} =
  SpectreKinetic.parse_al(~s(SEND EMAIL TO="dev@example.com" BODY="Hello"))
```

For planning against your application's tools, load a registry with
`SpectreKinetic.load_runtime/1` and call `SpectreKinetic.plan/3`. Application
code owns execution of the resulting proposal. See the
[standalone registry and planner example](docs/STANDALONE.md).

## Optional Spectre integration

Add Spectre Core from Hex and Kinetic from GitHub to an AgentServer application.

```elixir
defp deps do
  [
    {:spectre, "~> 0.5.4"},
    {:spectre_kinetic, github: "elchemista/spectre_kinetic", tag: "0.2.1"}
  ]
end
```

Run `MIX_ENV=test mix deps.get --check-locked` and `mix test` to test against
Spectre 0.5.4 from Hex. Set `SPECTRE_PATH=../spectre` only to test a sibling checkout.

### Register actions in the Stack

Pass your action module once with `actions:`. Kinetic registers every public
function in that module annotated with `@al`. To add another action, add its
annotation and function to the module. The Stack declaration stays the same.

```elixir
defmodule MyApp.MailActions do
  use SpectreKinetic
  @al ~s(SEND EMAIL TO="dev@example.com" BODY="Hello")
  @doc "Simulates sending an email for this example."
  @spec send_email(String.t(), String.t()) :: {:ok, map()}
  def send_email(to, body), do: {:ok, %{to: to, body: body, simulated: true}}
end

defmodule MyApp.MailAI do
  use Spectre.Stack
  install Spectre.Kinetic, actions: MyApp.MailActions
end
```

`@al` gives Kinetic an example of the Action Language that invokes the next
function. Here `SEND EMAIL` selects `send_email/2` and `TO` and `BODY` supply
its arguments. The registration also creates the GAM operation
`{:kinetic, :send_email}` using the default provider ID `:kinetic` and the
function name `:send_email`.

### Do I need `mode:` or `modes:`?

Both are optional. They set the action's effect classification in the catalog.
Use `:read` for reads, `:write` for changes such as sending an email and
`:destructive` for destructive changes such as deleting a record.

| Configuration | Effect |
| --- | --- |
| `actions: MyApp.MailActions` | Registers all annotated actions with an unspecified mode (`nil`). |
| `mode: :write` | Sets the default for every action in the module. |
| `modes: [send_email: :write]` | Sets the mode for the named function. Entries override the default. |

For example, with `mode: :write, modes: [lookup_contact: :read]`, a
`lookup_contact/1` action would be classified as a read and the rest as writes.
`mode: :closed_moves` is accepted for compatibility with older examples.
In 0.2.1 it has the same effect as leaving `mode:` unset. GAM permissions and
confirmation rules are set separately by the host.

### Generate, prepare and propose

![Model output goes to Kinetic. The Server submits the prepared proposal to GAM to authorize execution.](docs/assets/readme-architecture.svg)

The Agent routes the input to the Server. The Server generates Action Language
and passes it to Kinetic through the `kinetic/3` helper provided by
`tools: MyApp.MailAI`.

```elixir
defmodule MyApp.MailServer do
  use Spectre.Server, tools: MyApp.MailAI, prompt_root: "priv/mail/prompts"

  def handle_flow({:mail, :send}, _input, ctx),
    do: generate(ctx, :send, planning: false, on_result: :draft)

  def handle_result(:draft, {:generated, response}, ctx),
    do: kinetic(ctx, response, on_result: :prepared)

  def handle_result(:prepared, {:prepared, %{actions: [], text: text}}, ctx),
    do: respond(ctx, text)

  def handle_result(:prepared, {:prepared, %{actions: [proposal]}}, ctx) do
    propose(ctx, proposal.operation, proposal.args,
      proposal_metadata: proposal.metadata, on_result: :sent)
  end

  def handle_result(:sent, {:governed, %{outcome: %{status: :succeeded}}}, ctx),
    do: respond(ctx, "The simulated email action completed.")

  def handle_result(tag, result, ctx), do: super(tag, result, ctx)
end

defmodule MyApp.MailAgent do
  use Spectre.Agent, stack: MyApp.MailAI, server: MyApp.MailServer
  model(MyApp.TextModel)
  flow :mail do
    on(:send, regex: ~r/^send email/i)
  end
end
```

`MyApp.TextModel` is your model adapter. `prompt_root:` points to the directory
where `generate(ctx, :send, ...)` finds `priv/mail/prompts/send.text.heex`.
Create that file with this prompt.

```text
When the request includes a recipient address and a message body, return
one Action Language expression using <al>SEND EMAIL TO="..." BODY="..."</al>.
If either field is missing, ask for it in plain text.

<%= Spectre.Prompt.data(@input.text) %>
```

- `{:mail, :send}` pairs the Agent's flow and route with the Server callback.
- `planning: false` leaves preparation to Kinetic. `on_result:` selects the
  next `handle_result/3` clause by tag. Here `:draft` receives the model reply
  and `:prepared` receives Kinetic's action list.
- `propose/4` submits the prepared operation and arguments to GAM. It carries
  the original `proposal_metadata:` so Spectre can check the binding.
  `:sent` handles the observed outcome after execution.

At Server startup, enable that operation and require human confirmation.

```elixir
{:ok, server} = Spectre.Server.start_link(
  agent: MyApp.MailAgent, consumer: self(),
  gam: [operations: %{{:kinetic, :send_email} => [confirm: true]}])
{:ok, _interaction} =
  Spectre.Server.input(server, ~s(send email to dev@example.com with body "Hello"))
```

The `consumer:` receives the presentation and the result. It shows the
recipient and body, then submits the user's decision. After approval, the
registered action returns a simulated receipt. Use the same policy mechanism
for your application's mail executor. [Managed GAM](https://github.com/elchemista/spectre/blob/0.5.0/docs/MANAGED_GAM.md).

Pass the full generated response to Kinetic. Its `model_output` holds the
Action Language. To call the same binding by scope, use
`call_tool(ctx, {:kinetic, :interpret}, response, on_result: :prepared)`.
If the Stack installation uses `as:`, use that installation ID in the tuple.

## Conversational flow navigation

With Kinetic 0.2.2 and Spectre 0.5.4, a model can change topics during
generation. For an application beside the two repositories, use these
dependencies in `mix.exs`.

```elixir
{:spectre, path: "../spectre"},
{:spectre_kinetic, path: "../spectre_kinetic"}
```

Declare eligible destinations in the Agent. A push temporarily suspends
the current topic, so a question about pets can interrupt a booking.

```elixir
flow :booking, navigation: [description: "Reservations", prompt: :booking] do
  on :availability
end

flow :policies, navigation: [description: "Pets on board", prompt: :policies, mode: :push] do
  on :pets
end
```

Select the decoder explicitly in the Server. You can use it without installing
a planner. The callback decides whether to request the move. Spectre validates
the destination and delivers the result with the updated context.

```elixir
def handle_flow(:unmatched, _, ctx), do: chat(ctx)

defp chat(ctx) do
  generate(ctx, ctx.navigation.prompt, navigation: Spectre.Kinetic.Navigation, on_result: :chat)
end

def handle_result(:chat, {:navigate, move}, ctx), do: navigate(ctx, move)
def handle_result(:navigate, {:navigated, _}, ctx), do: chat(ctx)
def handle_result(:chat, {:error, _}, ctx), do: respond(ctx, "Could you rephrase that?")
def handle_result(:navigate, {:error, _}, ctx), do: respond(ctx, "Which topic do you mean?")
def handle_result(tag, result, ctx), do: super(tag, result, ctx)
```

Include the following instructions in the `chat`, `booking` and `policies`
text prompts alongside each topic's own guidance.

```heex
<%= JSON.encode!(@navigation) %>
If a topic change is necessary, output only ENTER FLOW <id> from choices,
RESUME FLOW <id> from suspended, or LEAVE FLOW to return to the nearest visible topic.
If both lists are empty, answer directly. Never combine a move with prose or an action.
User message: <%= Spectre.Prompt.data(@input.text) %>
```

The decoder accepts one bare command such as `ENTER FLOW booking` or one
Action Language entry such as `<al>RESUME FLOW booking</al>`. IDs are
case-sensitive and limited to 255 UTF-8 bytes. Start an ID with a Unicode
letter, number or underscore. Combining marks and hyphens are also allowed
after the first character. Copy the exact ID from the menu, for example
`ENTER FLOW attività`. An inline `al:` in ordinary prose stays public.
Mixed output returns `{:error, :invalid_flow_control}`.

Spectre removes `<think>` blocks before decoding. A complete command after
the block is valid. A command split by a block returns
`{:error, :fragmented_control}`. Entering a suspended topic resumes it.
Spectre hides stream previews and allows one navigation attempt per turn.
This example calls the model again after a move to answer with the new
prompt. A normal reply takes one generation.

Navigation never creates an action proposal. Use separate generations for
action proposals and submit them through GAM as shown above. Run
`mix test test/spectre_kinetic/navigation_test.exs` to exercise the full
Server integration with the locked Hex package.

## Result and recovery contract

`kinetic` returns `{:prepared, %{text: text, actions: proposals}}` to the named
`handle_result/3` callback. Preserve each proposal's provider, schema hash,
owner and scope metadata when calling `propose`. Planning never invokes the
action function. Empty/multiple proposals and errors are application decisions;
the single-proposal example intentionally falls back to the Server default.

The callback returns a context containing commands. Spectre checkpoints the
outbox before workers run, projects portable results and dispatches the next
callback. Streaming previews are not consolidated plans. Cognitive planning is
repeatable. The later governed effect has its own reconciliation lifecycle.


## Direct APIs and further reading

- [Standalone planning, classifiers, training and runtime guide](docs/STANDALONE.md)
- [Public API contract](docs/PUBLIC_API.md)
- [Migration guide](docs/MIGRATING_TO_SPECTRE_0_4.md)
- [Classifier training](TRAIN.md)
- [Changes in this branch](CHANGELOG.md)

## Runtime and examples

The generated `kinetic` helper also works in [Activity callbacks](https://github.com/elchemista/spectre/blob/0.5.0/docs/ACTIVITY_MOUNTS.md).
Mounted Activities share the root's GAM Domain; enable governed operations on the root and
allow them in the mount's `governed:` references. The
[core tool guide](https://github.com/elchemista/spectre/blob/0.5.0/docs/STACK_TOOLS.md) covers scheduling and recovery.
[Managed GAM](https://github.com/elchemista/spectre/blob/0.5.0/docs/MANAGED_GAM.md) covers consent and registered execution.

See the [LiveView demo](https://github.com/elchemista/demo_spectre) for an application,
the [Spectre guides](https://spectre.guide) for articles, and the
[release audit](https://github.com/elchemista/spectre/blob/0.4.1/docs/RELEASE_0_4.md) for verified revisions.
