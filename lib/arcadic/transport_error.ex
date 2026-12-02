# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.TransportError do
  @moduledoc """
  Represents a connection or protocol failure. The transport supplies
  the value-free `reason` atom.

  HTTP examples include `:econnrefused`, `:closed`, and `:timeout`.
  Bolt may also report `:bolt_protocol_error`, `:transaction_error`,
  `:cursor_open`, or `:cursor_already_open`. A server-reported failure
  uses `Arcadic.Error`.

  gRPC reports `:not_sent` if the connection could not open the request or
  the peer explicitly proves it did not process the stream. An opt-in
  managed transaction retry may retry this verdict.

  HTTP and gRPC report `:outcome_unknown` for an explicitly unconfirmed server
  outcome. gRPC also reports it when a request may have reached the server
  and its reply is lost, oversized, or otherwise invalid. The operation may
  have taken effect. Reconcile its state before repeating it.
  """

  defexception [:reason]

  @type t :: %__MODULE__{reason: atom()}

  @impl true
  @spec message(t()) :: String.t()
  def message(%__MODULE__{reason: reason}), do: "ArcadeDB transport error: #{inspect(reason)}"

  # Value-free fallback: a wrong-typed argument raises instead of echoing it via
  # FunctionClauseError blame.
  def message(other) when not is_struct(other, __MODULE__),
    do: raise(ArgumentError, "expected an Arcadic.TransportError")

  defimpl Inspect do
    def inspect(err, _opts), do: "#Arcadic.TransportError<#{inspect(err.reason)}>"
  end
end
