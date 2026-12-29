# Standalone paired POS + Red Witness court for AshPPlan.PlawCli (zero Mix/ExUnit).
# Run in hermetic env -i with OTP 29 + Elixir 1.20.5-otp-29:
#   elixir /Users/sac/ash_pplan/test/plaw_cli_red_witness.exs

Code.require_file("/Users/sac/ash_pplan/lib/ash_pplan/plaw_cli.ex")

alias AshPPlan.PlawCli

# --- Positive Controls (direct pattern matching) ---
{:ok, %{"name" => "plaw", "abi_revision" => "planlaw-slice-v1", "opcodes" => 32}} =
  PlawCli.version()

{:ok, %{"count" => 32, "opcodes" => opcodes}} = PlawCli.opcode_list()
32 = length(opcodes)

{:ok, %{"count" => 82, "refusals" => refusals}} = PlawCli.refusal_list()
82 = length(refusals)

:ok = PlawCli.verify_sha512("sha512:" <> String.duplicate("a", 128))

# --- Red Witnesses ---
{:error, {:plaw_binary_missing, _}} = PlawCli.version(bin: "/tmp/no_such_plaw_binary")
{:error, {:plaw_refused, _, _}} = PlawCli.exec(["nonexistent-subcommand"])
{:error, {:refusal, "0xE820", :legacy_32byte_digest_rejected}} = PlawCli.verify_sha512("sha256:" <> String.duplicate("b", 64))
{:error, {:refusal, "0xE820", :truncated_or_uppercase_sha512_rejected}} = PlawCli.verify_sha512("sha512:" <> String.duplicate("a", 64))
{:error, {:refusal, "0xE820", :truncated_or_uppercase_sha512_rejected}} = PlawCli.verify_sha512("sha512:" <> String.duplicate("A", 128))
{:error, {:refusal, "0xE820", :invalid_digest_prefix}} = PlawCli.verify_sha512("md5:deadbeef")
{:error, {:refusal, "0xE820", :invalid_digest_type}} = PlawCli.verify_sha512(12345)

IO.puts("ALL_ASH_PPLAN_PLAW_CLI_COURTS_PASSED pos=4 rw=7")
