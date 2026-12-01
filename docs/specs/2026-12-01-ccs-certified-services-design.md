# CCS certified services: catalog, certification and SDK

Status: draft for the owner's approval, 2026-12-01.
Companion to `2026-11-11-ccs-community-token-design.md` (the CCS token). This document replaces its section 8 (registry and services) and changes the parts listed in section 12.

Decisions are marked in two ways:
- **[owner]**: the project owner decided it in the design conversation of 2026-12-01;
- **[proposal]**: a choice made while writing this document, which the builder may revisit if they find a better option.

## 1. Intent

CCS has value only if people spend it on something real. Otherwise node operators have no reason to hold or convert into it **[owner]**. This design defines how anyone can build a service paid in CCS, and how community nodes earn from it.

**The idea in one paragraph.** A developer writes a service with a small SDK, in a few lines. The service runs next to a community node, or on its own with the standalone gateway, with no node at all **[owner, 2026-12-01]**. It is listed in a catalog that only community nodes keep and sell access to. Clients pay in CCS directly to the wallet of whoever serves them. On request, the service is **certified**: the blockchain records that the call happened, between whom, when, and the fingerprints of what went in and out, never the data itself. The same certification layer wraps existing technologies (MCP, AMQP, Kafka, DDS), so that they keep working as they do and gain a verifiable record of what passed through them **[owner]**.

**Why:**
- The CCS draft had one paid service (certified history) and a registry inside the token contract. That is too narrow to create demand, and it puts everything in one contract that can never be changed.
- Developers must be able to define a new service without learning the internals of Credits: "nobody must go mad over dynamics and concepts" **[owner]**.
- Community nodes need income that official nodes cannot have. That is the reason to run the community software.

## 2. Goals

1. **Simple to build.** A service is a function plus its input and output types and a price. Everything else is done by the SDK **[owner]**.
2. **Catalog only on community nodes.** Information on the available services is a paid service that only community nodes offer **[owner]**.
3. **Addressing by public key.** No IP address is stored anywhere. A service is reached through the provider's public key (its node key, or its wallet key in standalone mode), and the key is resolved to the current address by the network, so the provider can move to another machine **[owner]**.
7. **Usable by everyone from day one, no node required.** Anyone can register and offer a service, or build an app that uses the network's services, with the standalone gateway and a wallet. Whoever uses it needs CS (fees) and CCS (payments, provider minimum) on their wallet, so the need for CCS exists from launch **[owner, 2026-12-01]**.
4. **Certified calls without data on the chain.** For a certified call, the chain holds the access record and the fingerprints of input and output. Whoever holds the data can prove that they used that service with that data **[owner]**.
5. **Direct payment.** The client pays the provider's wallet in CCS. A provider's node detects the incoming CCS by reading the chain **[owner]**.
6. **Certification as a layer.** Existing messaging and data-distribution technologies are wrapped, not replaced, and certification can cover delivery to every subscriber **[owner]**.

## 3. Non-goals and anti-goals

**Non-goals:**
- No change to consensus, block format or the official nodes. Everything on the chain is ordinary contract calls.
- No guarantee that an answer is *correct*. Certification proves that a call took place with given input and output **[owner]**. A service may add its own correctness check (section 8.4).
- No hiding of the provider's IP from the client that calls it. The registry stores no IP; the client still connects to the provider [proposal: the owner's concern was not storing the IP; relaying through other nodes is out of scope].
- No split of service payments towards the CCS stocks or the participation reward. The provider receives the whole payment **[owner]**: community nodes already earn through the catalog.

**Anti-goals: the project fails, even if it works technically, if:**
- writing a service needs knowledge of Credits contracts, transactions or the p2p protocol;
- sensitive data, or anything from which it can be guessed, ends up on the chain;
- a node operator has to do anything to keep earning beyond running the node (carried over from the CCS draft);
- a correct node can end up with a different chain state because of this feature.

## 4. Constraints from the platform

- **Contracts are isolated** (see `knowledge/platform/contract-isolation.md`). A contract cannot call another contract, read its state, or receive value from it. A CCS transfer only changes the balance table inside the CCS contract; the recipient, wallet or contract, is not told.
  - Therefore no contract can check that a CCS payment took place. Payments are checked by the receiving **node**, which reads the chain.
  - CCS "sent" to a contract address could never be moved again. No design here sends CCS to a contract.
- **Throughput and cost.** Mainnet produces a block about every 1.26 s; a contract call costs about 0.0175 CS in fees regardless of state size (measured for the bridge design, 2026-11). One transaction per message is impossible for streaming systems; fingerprints are batched (section 8.3).
- **Contract state is public and permanent.** Anything written to a contract can be read for free through any node, including official ones. The catalog therefore does not live in a contract (section 6).
- **Public key addressing exists.** The node's p2p network is Kademlia; a node's `NodeId` is derived from its public key (`net/src/transport.cpp:32`, `toNodeId`), and `SendDirect(NodeId)` finds the node and delivers to it (`p2p/src/host.h:37`). A wallet is not a p2p node and reaches the network through a node.
- **Executor build 1518** on mainnet: the certification contract must work with it and stay within its time and size limits (no loops over unbounded data).

## 5. The parts

| Part | Where | Role |
|---|---|---|
| CCS contract | chain | Token, internal CS ↔ CCS market with floor fund, participation reward (CCS draft) |
| Catalog | off chain, in every community node | Signed service entries, spread over p2p; queried for a fee |
| Certification contract | chain | Batched fingerprints of certified calls and messages; no money, no data |
| Service gateway | inside the community node, or standalone next to an app **[owner, 2026-12-01]** | Local interface for the SDK: p2p transport, payment detection, signing, anchoring |
| SDK | next to the node, one library per language | What the developer uses |
| Adapters | in the SDK | MCP, AMQP, Kafka, DDS wrappers on top of the certification layer |

### 5.1 How the parts connect

```
           Client (wallet, app, agent)
             │ pays CCS          │ calls over p2p (by public key)
             ▼                   ▼
   ┌──────────────┐     ┌─────────────────────────────────────────┐
   │ CCS contract │     │ Community node                           │
   │ (balances)   │     │  service gateway ── catalog copy          │
   └──────────────┘     │        │                                  │
          ▲             │        ▼ local API                        │
          │ reads       │  SDK + service code (any language)        │
          └─────────────┤        │                                  │
                        └────────┼──────────────────────────────────┘
                                 ▼ batched fingerprints
                       ┌────────────────────────┐
                       │ Certification contract │
                       └────────────────────────┘
```

## 6. The catalog

**What an entry holds:**
- category (e.g. `random.number`, `history.wallet`, `storage.file`, `mcp.tool`);
- provider public key: the node key, or the wallet key of a standalone gateway; it is also the wallet that receives payments and holds the minimum CCS;
- the interface: a JSON description of methods, input and output types, generated by the SDK; for REST services an OpenAPI document, for SOAP a WSDL **[owner: the registry carries the API, the protocol and the security to apply]**;
- protocol and transport (call-response, stream, publish-subscribe), and the security required (certified or not, encryption);
- price in CCS per call, per message, per GB-month or per period;
- version and expiry time;
- signature of the provider key over all of the above.

**Category interfaces** [proposal]. A category may carry a reference interface. A provider that declares conformance must implement it exactly, so a client can switch provider without changing code. The SDK checks conformance before publishing.

**Where it lives** [proposal, from the owner's requirement that only community nodes offer it]:
- Each community node keeps a full copy. Entries spread between community nodes over the existing p2p network as signed messages; a node accepts an entry only if the signature matches the provider key in it.
- Entries expire unless renewed by the provider (e.g. every 24 hours), so the catalog drops services that are gone.
- Optionally a node anchors a fingerprint of its catalog in the certification contract from time to time, as a proof of what was listed when. Not needed for operation.

**Why off chain.** Contract state is readable by anyone through any node; an encrypted catalog would need a key shared by all community nodes, which would leak. What community nodes sell is a catalog that is current, complete and carries quality data. A buyer can copy one answer; the value is in asking again.

**What a query returns** (the paid catalog service):
- matching entries, full interface documents;
- the provider's current reachability, resolved from the public key over p2p;
- quality data the node measured itself: availability, response time, failed certifications [proposal].

**Paying for the catalog.** A catalog query is itself a service like any other (section 7): the client picks a community node, pays it, asks. The node that answers keeps the fee **[owner]**. Any community node can serve the catalog, pruned or full.
- **Your own node is free** **[owner, 2026-12-01: paying yourself makes no sense]**: the operator of a community node already holds the full catalog and queries it locally, with no payment and no transaction. The same holds for calling services that run on one's own node: no payment; certification still possible if wanted, at the cost of the anchoring fee only. Payment applies only when a client asks another party's node. This is also a reason to run a community node. A standalone gateway has no catalog copy: it pays for catalog queries like any client.

**Clients without a community node.** A wallet connected to an official node cannot reach the p2p network. Two ways in, both kept **[owner, 2026-12-01]**:
- the public API of any community node (address known from a bootstrap list in the wallet);
- the mailbox: the client writes a request to the certification contract, community nodes watching the contract see it, and the chosen node answers through the contract, encrypted to the client's public key. Slower (two transactions, a few seconds) but needs no community node address.

**Abuse** [proposal; replaces the CCS draft's deposit, which a contract could no longer hold or forfeit]. A proof of cheating is self-verifying: for example a provider-signed answer that contradicts the chain, or a signed record whose root was never anchored. A proof spreads over p2p like an entry; every community node checks it itself and drops that provider key from its catalog. No vote or quorum is needed, so no on-chain list of nodes is needed either. Poor quality without proof (slow, often offline) only lowers the provider in each node's quality data. **Spam** **[owner: minimum CCS balance]**. A catalog node accepts an entry only if the provider's wallet (node wallet, or the standalone gateway's wallet) holds at least a minimum CCS balance, which every node reads from the chain. The CCS are not locked, only held: one key costs that balance, many fake keys cost it many times, and providers create steady demand for CCS. An entry whose wallet falls below the minimum is dropped at the next check.
- **The minimum is a value, not a quantity** **[owner, 2026-12-01]**: the provider must hold CCS worth at least X CS at the current curve price of the CCS contract. Every node computes that price from the contract's state, so the check stays automatic. While CCS is cheap (at launch) more CCS are needed; as it appreciates fewer are, and the cost of a fake key stays roughly constant. X comes from the economic simulation.
- **At launch nobody holds CCS, and that is not a blocker**: the CCS contract itself sells from its sale stock at the curve price, with no counterparty needed, and community nodes receive the participation reward from the first period. A provider buys the minimum from the contract with CS, or accumulates it as a node.

## 7. The call, from both sides

### 7.1 Provider

1. Runs a community node with the services option on, or the standalone gateway with a wallet (section 7.3).
2. Writes the service with the SDK (section 9) and starts it.
3. The SDK builds the entry, the gateway signs it with the node key and publishes it to the catalog.
4. For each call the gateway checks the payment, hands the request to the service code, returns the signed answer, and for certified calls adds the fingerprints to the current batch.
5. CCS received stay in the provider's wallet; the operator may sell them back for CS in the CCS contract or spend them.

### 7.2 Client

```
Client                    Catalog node (community)         Provider (community)
  │ 1 pay X CCS ─────────► node wallet
  │ 2 query + payment tx ►  checks payment on chain,
  │ ◄────────────────────── answers: providers, keys, interfaces, prices
  │ 3 pay Y CCS ──────────────────────────────────────────► provider wallet
  │ 4 call over p2p + payment tx + salt ─────────────────► checks payment, runs
  │ ◄──────────────────────────────────────────────────── signed answer + receipt
  │ 5 certified: fingerprints anchored in the next batch;
  │   the client later fetches its inclusion proof
```

**Payment.**
- A payment is an ordinary CCS transfer to the provider's wallet. The client passes the transaction id with the request.
- The provider's gateway accepts the call only when that transfer is in a block at least D blocks deep, from the client's wallet, to its wallet, for at least the price, and not used before [proposal: D = 10 blocks, about 13 s, the bridge's signing depth].
- To avoid one transaction per call, a client may prepay a balance with a provider: one transfer, then calls deduct from it, recorded by the provider [proposal]. Prepaid balances are the provider's off-chain promise; a provider that does not honour them is dropped from the catalog like any cheater.

**How a client reaches a provider** [proposal]. A client is usually not a p2p node. The client SDK talks to a service gateway: its own standalone gateway, the gateway of its own community node, or that of any community node that offers a public client interface (listed in the catalog like any service). That gateway resolves the provider's public key and forwards the call over p2p with `SendDirect`; the answer comes back the same way. The provider's address is never stored, and the client never needs it. Streaming adapters (Kafka, AMQP, DDS) keep their broker connections as they are; only certification goes through a gateway.

**Client signature** [proposal]. The client signs every request with the key of the wallet that paid: the signature covers provider key, method, payment tx id, `H(salt ‖ input)` and a nonce. The provider accepts a payment tx only with a request signed by the paying wallet's key, so a payment seen on the chain cannot be reused by someone else, and a provider cannot invent calls from a client.

### 7.3 Standalone gateway (no node)

**[owner, 2026-12-01: standalone from the first release, so that anyone can register services directly and apps can use the network without a node]**. The gateway is one program built from the node's p2p code. It runs embedded in a community node or alone next to an app; the SDK talks to it the same way in both cases.

| | In a community node | Standalone |
|---|---|---|
| Joins the p2p network as | the node | a light peer: no blocks, no consensus |
| Identity and payment wallet | node key | the app's wallet key |
| Payment and minimum-balance checks | its own chain copy | the public API of nodes (official ones too), asking two nodes and requiring the same answer [proposal] |
| Anchoring fingerprints | transaction from the node wallet | transaction from the app's wallet, sent through a node's API |
| Catalog | full copy, free to its operator | none; queries a community node and pays |
| Needs on the wallet | CS for anchoring fees | CS for fees, CCS for the provider minimum and for paying services |

**Costs of standalone mode** [proposal]:
- **Trust.** Payment checks depend on the nodes it asks; a lying node can only make the provider serve unpaid calls. Two nodes that must agree reduce this.
- **Reachability.** To receive calls it needs a reachable port; the p2p library already tries UPnP (`p2p/src/network.cc:108`). A standalone app that only *uses* services needs no open port.
- **Shared network.** Light peers join the same p2p network as official nodes; this must be tested on our testnet with the official build before mainnet (section 14).
- **The catalog stays a community-node service.** The standalone gateway does not keep or serve the catalog. Nothing stops a modified gateway from doing so; that risk is accepted.

**Node watching** **[owner]**: the gateway watches the CCS contract's transfers whose recipient is its wallet, and the certification contract's mailbox entries addressed to it. It reads; it never changes how the node validates or executes blocks. In standalone mode it reads the same through the public API of nodes.

## 8. Certification

### 8.1 What is certified

For each certified call or message a **record** is made **[owner]**:
- client public key, provider public key, service category and method;
- time;
- `H(salt ‖ input)` and `H(salt ‖ output)`;
- the client's signature over the request (section 7.2), the provider's signature over the whole record, and for deliveries the receiver's signature (section 8.2).

Records are batched (section 8.3): the chain holds one Merkle root per batch, in a transaction from the anchoring wallet; each record is a leaf. **The client receives its record and inclusion proof as soon as the batch is anchored and keeps them** [proposal]; proving use later needs only the client's own files and the chain, never the provider. The provider's gateway keeps leaves for a period (e.g. 90 days) as a convenience, not as a duty. Never the data. **The salt** is a random 32-byte value per call, known only to the parties [proposal]. Without it, a predictable input (a wallet address, a tax code, a date) could be recovered from its hash by trying every possibility. To prove use later, a party shows the data, the salt and the inclusion proof.

### 8.2 Delivery to many receivers

For publish-subscribe and streams, certification can cover delivery: each subscriber's SDK returns a **signed receipt** for every message it receives, and receipts go into the same batch **[owner: certification that all participants received the data]**. The broker alone cannot prove what others received, so receipts are required. A missing receipt within a set time is itself recorded, so "not delivered to subscriber S" is provable too [proposal].

### 8.3 Batching

[proposal] The gateway collects fingerprints and receipts over a window (e.g. 10 s, or N items, whichever first), builds a Merkle tree, and writes **one transaction** with the root, the window and the count to the certification contract. Each party receives its leaf's inclusion proof from the gateway. One transaction per window costs about 0.0175 CS no matter how many messages it covers.

### 8.5 The certification contract

[proposal]
- **Stateless.** The anchoring call carries root, window and count, checks their format and stores nothing; the transaction's signature identifies the anchoring wallet. Methods in section 15.2. The record is the transaction itself, permanent in the chain; contract state never grows. The mailbox works the same way: a request or an answer is a transaction to the contract, read by nodes from blocks.
- **Open to anyone.** Any wallet may anchor; an anchor is worth what its signer is worth. Spam costs the spammer the transaction fee and adds no contract state.
- **Immutable, no owner.** It holds no money and no state, so a replacement is just a new deployment that the SDK switches to. Deployment on mainnet needs the owner's approval.
- **Fees.** Anchoring transactions come from the provider's wallet (node wallet or standalone wallet) and are paid in CS. The gateway warns the operator when the wallet runs low and refuses new certified calls when it cannot anchor; uncertified calls continue. The price of a certified service covers its share of anchoring.

### 8.4 Correctness, when a service wants it

Certification proves that a call took place, not that the answer was right. Services whose answer can be recomputed from chain data (wallet history, contract history) can be checked by any other full node, and a wrong signed answer is a proof of cheating (section 6, abuse). Services with randomness use `svc.random`, which derives the value from the node's signature over the request and salt, so the provider cannot pick a favourable result and anyone can check it [proposal].

## 9. The SDK

**Approach: A, gateway plus thin SDKs** **[owner]**, with the gateway also standalone **[owner, 2026-12-01]**. The gateway exposes a local interface (localhost only) for p2p transport, payment checks, signing and anchoring. Each SDK is a thin client of that interface. Keys never leave the gateway, the delicate part is written once, and an SDK is small enough to port to several languages. The SDK packages ship the standalone gateway binary for Linux, Windows and macOS, so a developer installs one package and runs [proposal].

**Language order** [proposal]: Python first, TypeScript second, Go third.

**What a developer writes** (illustrative):

```python
from ccs_sdk import Service, certified

svc = Service(name="random.number", price_ccs=0.01,
              description="Certified random number")

@svc.method(input={"min": int, "max": int}, output={"value": int})
@certified
def generate(req):
    return {"value": svc.random(req.min, req.max)}

svc.run()
```

**What the SDK does without being asked:** builds the interface from the types, publishes and renews the catalog entry, receives calls, refuses unpaid ones, salts and fingerprints certified calls, fetches inclusion proofs, and exposes them to the client side with `client.proof(call_id)`.

**Client side** in the same SDK: `catalog.find(category)`, `client.pay(provider, amount)`, `client.call(...)`, `client.verify(data, salt, proof)`.

**Adapters** **[owner: MCP, AMQP, Kafka, DDS, and similar]**. Each adapter wraps the standard client or broker library and calls the certification layer on every message: the broker stays standard and can run anywhere; the certification goes through the gateway of a community node.

| Adapter | Certifies | Order [proposal] |
|---|---|---|
| Call-response (core) | request and answer | 1 |
| MCP | each tool call: tool, input, result; an auditable record of what an AI agent did | 2 |
| Kafka or AMQP | each published message and each consumer's receipt | 3 |
| DDS | each sample and each subscriber's receipt | 4 |

## 10. Where community nodes earn

| Income | Who gets it | Official node? |
|---|---|---|
| Participation reward in CCS | community nodes signing blocks (CCS draft) | no |
| Conversion of CS reward at a reduced fee | community nodes (CCS draft) | no |
| Catalog queries | the community node chosen by the client, pruned or full | no |
| Services, certification, storage | the provider, 100 % | no |

The flow of value: new users bring CS into the CCS contract's reserve to buy CCS; CCS go to catalog nodes and providers; they sell CCS back for CS or spend them on other services.

## 11. First services, as SDK examples

[proposal, to be confirmed by the owner]:
1. **Catalog** (needed by everything else; earns for every community node).
2. **Certified random number** (the owner's example; smallest complete service).
3. **Certified wallet history** (carried over from the CCS draft; recomputable, needs a full node; real customers such as third-party wallets).
4. **MCP adapter** with an example tool.

File storage and a database are later services: storage needs periodic proof that files are still held (random challenges by other nodes); a database needs proof that its content was not changed, which is harder.

## 12. Changes to the CCS token draft of 2026-11-11

- **Section 8 (registry and services)** is replaced by this document. The registry is no longer in the CCS contract.
- **Service payments** go directly to providers' wallets; the split towards stocks and the participation pool (CCS draft 8, step 4) and the service-price rule (CCS draft 12, rows "base price" and "split") are dropped.
- **Registration cost and deposit** in CCS (CCS draft 8, "Cost") cannot be held by a contract any more; replaced by a minimum CCS balance held by the provider and by self-verifying proofs of cheating (section 6).
- **Goal 6 and non-goal "storage, messaging…"**: messaging and data distribution are now in scope through adapters; storage remains later.
- The CCS contract becomes token + market + participation only, which makes it smaller and easier to review.

## 13. Open points

1. **Minimum CCS value** for providers (section 6): X CS at the curve price, from the simulation.
2. **Reading CCS transfers**: the first task is a probe that the gateway can read `transfer` calls to the CCS contract and their success from stored blocks, on pruned nodes too, with executor 1518. If it cannot, payment checks change. The standalone gateway needs the same through the public API (transactions of a wallet, contract call results).
3. **First adopters**: AI-agent developers (MCP) or companies with existing Kafka/AMQP; sets the order of adapters after the core.
4. **Legal**: the MiCA check planned for CCS must cover paid services and certified records; the 2026-12-01 analysis of CCS and USDT adds the USDT entry route.
5. **Gateway interface**: HTTP/JSON or gRPC on localhost; left to the builder.

## 14. Testing and release

- **Gateway**: unit tests for payment checks (depth, amount, replay), batching and proofs, in both modes; property test: every leaf's proof verifies against the anchored root.
- **Certification contract**: executor harness against build 1518 and the community executor (`ci/contracts`).
- **Private network**: official and community nodes together, plus standalone gateways as light peers; services, catalog spread, certification; official nodes keep working normally with light peers in their routing tables; a node syncing from scratch ends with the same state digest.
- **SDK**: the four first services as examples and as end-to-end tests.
- **setup.sh / setup.ps1** offer the services option, and setup-test covers it.
- **No wait for the CCS contract** [proposal]: gateway, catalog, certification and SDK are built and tested on our own testnet against a stand-in v1 token with the same transfer interface. The real CCS contract plugs in when it exists.
- **Release order**: our own testnet first, then the economic simulation (extended to service demand), the legal check, mainnet.

## 15. The contracts

Two contracts, and only two **[proposal, 2026-12-01, at the owner's request for contract details]**. Everything else (catalog, payments, prepaid balances, receipts) lives in gateways or in ordinary CCS transfers. Both are Java contracts on `com.credits.scapi.v3.SmartContract`, work with executor build 1518 (checked with `ci/contracts/executor_harness.py` against 1518 and the community executor) and take arguments only of types the node checks before sending: `String`, `BigDecimal`, `int`, `long`, `boolean`, `byte[]` (`docs/tokens.md`).

| Contract | Holds | Changes after deploy | Who calls it |
|---|---|---|---|
| CCS contract | CCS balances, stocks, CS reserve, floor fund, participation ledger, committee | never; replaced only through the committee's exit procedure (CCS draft, section 10) | wallets, community nodes, gateways (getters) |
| Certification contract | nothing | never; a new version is a new deployment | gateways, wallet-only clients (mailbox) |

### 15.1 CCS contract

The token of the CCS draft, minus the registry and the service payments (section 12). Grouped by purpose; names are illustrative, the builder fixes them.

**Token** (`com.credits.scapi.v1.BasicTokenStandard`, so the wallet and the node's token API already show it; amounts `BigDecimal`):

| Method | Notes |
|---|---|
| `getName`, `getSymbol`, `getDecimal`, `totalSupply`, `balanceOf`, `allowance` | getters, free through the API |
| `transfer(String to, BigDecimal amount)` | the service payment: a provider's gateway recognises it by initiator, `to` and amount; refused while paused and to the contract's own address or the certification contract (CCS there would be stranded) |
| `transferFrom`, `approve` | ERC-20 semantics, as `samples/contracts/Token.java` |
| `burn(BigDecimal)` | allowed; fewer CCS in circulation raise the floor |
| `setFrozen(boolean)` | the interface requires it; always fails. Pausing is the committee's (CCS draft, section 10) |

Amounts are checked as in the template: positive, no more decimals than the token, balances stored at the token's scale.

**Market** (CCS draft, section 6):

| Method | Notes |
|---|---|
| `payable(BigDecimal cs, byte[] userData)` | buying: a plain CS transfer to the contract buys CCS from the sale stock at the curve price. `userData` may carry the minimum CCS the buyer accepts (UTF-8 decimal); below it the call fails and the node returns the CS (as `samples/contracts/Counter.java` describes). A conversion fee applies instead of the purchase fee when the initiator is a registered node wallet within its conversion allowance |
| `sell(BigDecimal ccs, BigDecimal minCs)` | CCS back to the sale stock; the contract pays CS with `sendTransaction` at the higher of curve price and floor value, minus the sell fee, rounded down to an amount a `double` represents exactly |
| `priceCs()` | getter: CS for one CCS at the current curve point |
| `quoteBuy(BigDecimal cs)`, `quoteSell(BigDecimal ccs)` | getters for wallets and SDKs |
| `floorValue()`, `stocks()` | getters: floor fund ÷ CCS in circulation; emission stock, sale stock, reserve, floor fund |

**Provider minimum** (section 6, **[owner: a value in CS at the curve price]**):

| Method | Notes |
|---|---|
| `providerMinCs()` | getter: X, a constant fixed at deployment from the simulation |
| `isProvider(String wallet)` | getter: `balanceOf(wallet) × priceCs() ≥ X` |

Catalog nodes and standalone gateways call `isProvider` instead of computing it themselves, so every implementation applies the same rule and the same X. Two nodes reading at slightly different heights may disagree at the margin; an entry is dropped only after failing two checks in a row [proposal], so a provider near the limit does not flicker in and out.

**Participation** (CCS draft, section 7): `registerNode()`, `submitReport(long period, int chunk, int chunks, String data)`, `confirmReport(long period, String hash)`, `claim(long period)`. Unchanged from the draft. Calls bounded in size; no loop over all nodes.

**Committee** (CCS draft, section 10): vote, confirm seat, approve pause, restore, replace, and in exit mode `exit` and `move`. Unchanged from the draft. A pause stops `transfer`, so service payments stop too; catalog checks (`isProvider`) keep working because getters do.

**Not in the CCS contract any more**: the registry, service prices, registration deposits, the payment split.

### 15.2 Certification contract

Stateless (section 8.5): every method checks its arguments and stores nothing. A record is the transaction itself; whoever holds its id can fetch it from any node with full history, or from the client's own saved copy of the transaction and its block.

| Method | Arguments | Checks | Who |
|---|---|---|---|
| `anchor` | `String root` (64 hex chars, SHA-256 Merkle root), `long fromMs`, `long toMs` (the batch window), `int count` (leaves), `int format` (leaf format version) | root well formed, `fromMs ≤ toMs`, `count ≥ 1`, `format` known | any wallet; gateways from the provider's wallet |
| `request` | `String to` (public key of the chosen catalog node or provider), `String paymentTx` (the CCS transfer that pays it, or empty for a free call), `byte[] payload` (encrypted to `to`) | `to` well formed, payload size ≤ a limit | wallet-only clients (mailbox) |
| `reply` | `String to` (the client's public key), `String requestTx`, `byte[] payload` (encrypted to `to`) | as above | the node that was asked |
| `version()`, `limits()` | | | getters: format versions, payload limit |
| `payable` | | always fails, so CS sent by mistake go back to the sender (minus the fee) | |

**Who signed the anchor.** The transaction's own signature identifies the anchoring wallet (the initiator); no extra signature argument is needed. An anchor counts as long as its transaction succeeded: a failed call (a format check failed) anchors nothing.

**How a record is verified later**, by anyone, with no help from the provider:
1. take the record, the salt, the data and the inclusion proof the client kept (section 8.1);
2. recompute `H(salt ‖ input)` and `H(salt ‖ output)` and check they match the record;
3. hash the record into its leaf and walk the proof to a root;
4. fetch the anchor transaction by id: target is the certification contract, method `anchor`, same root, succeeded, initiator = the provider's wallet, window contains the record's time;
5. check the signatures in the record against the client's and provider's keys.

The SDK does all of this in `client.verify(data, salt, proof)`.

**The mailbox, end to end** (section 6, clients without a community node):
1. The client picks a node from the bootstrap list in its wallet and pays it in CCS with a `transfer`.
2. It sends `request(to, paymentTx, payload)`: payload encrypted to the node's key, holding the query and a return key.
3. The node sees the request in a block, checks the payment as for any call (section 7.2), and answers with `reply(clientKey, requestTx, payload)`.
4. The client's wallet watches the contract for replies addressed to it.

Two client transactions, one node transaction; the node's CS fee for the reply is covered by the price it asks. A request without a valid payment is ignored and costs the sender its fee.

**Sizes and costs.** Each call costs about 0.0175 CS in fees. The payload limit must fit the transaction and argument limits of the node and executor 1518; the probe of open point 2 measures it, and longer answers are split by the builder across several replies.

**Finding the transactions.** A node gateway reads them from its blocks. A standalone gateway and a wallet read them through the public API (a contract's transactions, a transaction by id); the probe of open point 2 confirms which API methods answer this on pruned and full nodes.

### 15.3 Deployment

- **Our testnet first**: the certification contract and a stand-in token with the CCS token interface and `priceCs`, `providerMinCs`, `isProvider` (fixed price), so gateway, SDK and catalog are tested before the real CCS contract exists (section 14).
- **Mainnet**: the certification contract can be deployed before the CCS contract; anchoring and uncertified services need no CCS. Each deployment needs the owner's approval.
- **Addresses** are constants in the gateway and the SDK, one list per network. A new certification contract version is added to the list; old ones stay valid for verification forever.
- **No owner key** in either contract: no admin method, nothing to withdraw, no upgrade path except a new deployment (CCS contract: only through the committee's procedure).

## 16. Left to the builder

- gateway interface and transport details;
- entry and receipt formats, hash and signature encodings (the node key is ed25519);
- batch window and size;
- final method names and exact payload limits of both contracts (section 15 fixes what they do);
- SDK package names and API details beyond section 9.
