# language: en
Feature: Voice note and session audio compile into a verified, human-gated platform update
  JTBD: when a stakeholder sends a voice note (WhatsApp) or a recorded session (Zoom), I want
  it ingested, transcribed, specified, built on staging and verified with no outbound action
  taken without my sign-off, so that platform.fnox.io changes track what was said.

  Background:
    Given a read-only snapshot of the WhatsApp ChatStorage.sqlite opened with immutable=1
    And the sender filter is read from env "JTBD_SENDER_JID_PREFIX"
    And the Zoom per-speaker folder is read from env "JTBD_ZOOM_DIR"
    And outbound WhatsApp write capability is absent from every tool in the run

  Scenario: Voice note from the filtered sender is ingested with provenance
    Given the sender has an .opus voice note in the media folder
    When the Intake MCP server scans new media
    Then the audio SHA-256 is recorded in the provenance ledger with sender and sent_at
    And a TranscriptArtifact is attached to an A2A Task in state "submitted"
    And voice notes from other senders are never read into the ledger

  Scenario: Zoom per-speaker tracks keep exact attribution
    Given a Zoom session wrote one .m4a per participant
    When the Intake MCP server scans new media
    Then each transcript segment carries the speaker of its source track
    And no diarization step runs

  Scenario: Spec compiler refuses a change that violates encryption or tenant isolation
    Given a TranscriptArtifact requesting cross-tenant data access
    When the Spec Compiler Agent diffs it against existing platform.fnox.io routes
    Then the A2A Task ends "rejected" with a typed refusal naming the violated rule
    And no Builder Agent Task is created

  Scenario: Accepted spec is built on staging and parked for sign-off
    Given a TranscriptArtifact whose spec passes the compiler
    When the Builder Agent implements it on an isolated staging branch
    And the Verifier Agent runs the Playwright checks
    Then the A2A Task records the commit hash and screenshot artifacts
    And the A2A Task state is "input-required"
    And the staging URL is reported locally to the operator

  Scenario: Nothing is sent back without the operator
    Given an A2A Task in state "input-required"
    When no operator approval is recorded
    Then no WhatsApp message is written
    And the receipt standing is "PARTIAL"

  Scenario: Replay yields the same ledger
    Given a completed run receipt
    When the ingest is replayed from the same audio files
    Then the SHA-256 ledger entries are byte-identical
