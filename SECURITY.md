# Security Policy

## Reporting a vulnerability

Please report vulnerabilities privately through
[GitHub Private Vulnerability Reporting](https://github.com/Goton-Labs/launchpad/security/advisories/new).
Do not open a public issue. The same contact is published at
`https://goton.fun/.well-known/security.txt` (RFC 9116).

Include:

- the affected contract or package and the network,
- step-by-step reproduction, ideally a Foundry test,
- the impact you expect and, if you have one, a proposed fix.

## Response times

- Acknowledgement within 24 hours.
- Triage and severity within 72 hours.
- Fixes are prioritised by severity.

## Scope

In scope:

- `contracts/src/core`, `contracts/src/chains` and `contracts/src/libraries`, as deployed at the
  addresses listed on https://docs.goton.fun/integration/contracts.
- `contracts/src/legacy`, only where a contract is still deployed and holds value.
- `packages/math-sdk` and `packages/contracts-abi`, where a mismatch with the contracts could
  mislead an integrator.

Out of scope:

- Third-party RPC endpoints, wallets and block explorers.
- Attacks that need a compromised device or leaked private keys.
- Known issues in third-party libraries that already have a published advisory.

## Safe harbor

We will not pursue legal action against researchers who act in good faith, test without
degrading service or draining user funds, and keep findings confidential until a fix is deployed.
