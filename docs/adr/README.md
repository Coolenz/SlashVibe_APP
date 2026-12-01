# Architecture Decision Records

This directory records the important decisions SlashVibe has adopted, and why.

## Reading order

Start with [0001](0001-macos-app-as-business-source.md) and [0003](0003-retain-four-target-layout.md), as the [knowledge-base index](../README.md) does: they decide where the business truth lives and how the targets are laid out. Then read the record that names the area you are changing. Every record here is adopted: a design still under discussion stays in an issue or a draft PR until the change lands ([Documentation rules](../governance.md)).

## Current Records

1. [0001 Mac App as the business source of truth](0001-macos-app-as-business-source.md)
2. [0003 Retain the four-target layout](0003-retain-four-target-layout.md)
3. [0006 Dictation capture line and settlement semantics](0006-dictation-capture-line-and-settlement.md)
4. [0007 Third-party process integration SDK and declarative configuration surface](0007-third-party-integration-sdk.md)
5. [0008 Display source switching and microphone subscription](0008-source-switching-and-audio-session.md)
6. [0009 Device runtime subprocess isolation](0009-device-runtime-process-isolation.md)
7. [0010 The host app and the device side couple only through contracts](0010-host-device-contract-separation.md)
8. [0013 Which microphone a dictation captures from](0013-dictation-microphone-policy.md)
