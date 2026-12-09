# Nexus Network Protocol 1

## Transport

- CC:Tweaked Rednet over a compatible modem peripheral.
- Rednet protocol name: `nexus.v1`.
- Nexus logical Device IDs are used for addressing.
- CC computer IDs are used only as Rednet transport addresses.
- Network Service is the only owner of `rednet.receive()`.

## Authenticated envelope

Every packet contains:

| Field | Meaning |
|---|---|
| `protocol` | Envelope schema version (`1`) |
| `message_id` | Sender-generated unique message identifier |
| `correlation_id` | Original request ID for a response |
| `sender` | Nexus Device ID |
| `target` | Destination Device ID or `*` |
| `type` | `event`, `request`, or `response` |
| `action` | Application-level action |
| `timestamp` | UTC epoch milliseconds |
| `sequence` | Process-local monotonically increasing counter |
| `payload` | JSON-compatible object |
| `auth` | HMAC-SHA256 over all fields except `auth` |

The authenticated representation is deterministic JSON: object keys are sorted, arrays retain order, and unsupported Lua values, non-string object keys, cycles and metatables are rejected.

## Authentication and replay checks

- HMAC-SHA256 uses the shared secret in `/nexus/system/network.key`.
- The key must contain at least 32 bytes. Use a randomly generated 256-bit or stronger secret.
- The same secret must be provisioned on every participating device.
- Messages outside the configured clock-skew window are rejected (default: five minutes).
- Duplicate `(sender, message_id)` pairs are rejected using a bounded in-memory cache (default: 512 entries).
- Maximum canonical message size defaults to 32 KiB.
- The service does not encrypt message contents.
- The key is stored as a plain local file. CC:Tweaked does not provide an operating-system permission boundary between programs running on the same computer, so malicious code on a member device may read it.

The shared-key design authenticates membership in the network, not a unique device cryptographic identity. Any member holding the shared key can forge messages claiming another Device ID. Do not treat `sender` as a strong identity until per-device credentials and authorization are implemented.

Replay state is in memory. Timestamp validation limits replay after restart, but depends on sufficiently synchronized system clocks. This is not equivalent to a durable sequence ledger.

## Discovery

1. A device broadcasts `network.hello` to `*`.
2. Receivers authenticate the message and remember `(Device ID, Rednet computer ID)`.
3. Each receiver sends a unicast `network.hello_ack`.
4. The initiator records the responding peer.
5. Peers expire after `peer_ttl` seconds without authenticated traffic.

Discovery is intentionally simple. There is no mesh routing, relay forwarding or automatic network bridge.

## Message flow

### Event

An event is sent once and does not expect a response. `Network.send()` returns local transport acceptance, not proof that the destination processed the event.

### Request / response

- Requests are addressed to one discovered Device ID.
- The sender stores a pending callback keyed by the request `message_id`.
- The receiver invokes the registered action handler.
- Returning a non-nil value automatically sends a response.
- Returning `nil` allows asynchronous handling; call `Network.respond(originalMessage, data, error)` later.
- The response carries the original request ID in `correlation_id`.
- The caller receives either `(data, nil, response)` or `(nil, error, response)`.
- Pending requests expire after the requested timeout (default: five seconds).

### Broadcast

Broadcast is intended for discovery and non-critical announcements. It has no per-device delivery confirmation and must not be used as proof that a critical operation succeeded.

## Public API

```lua
Network.init(deviceConfig, options) -> boolean, error?
Network.open(preferredModem?) -> boolean, modemNamesOrError
Network.on(action, callback)
Network.off(action)
Network.setAuthorizer(callbackOrNil)
Network.discover() -> boolean, messageIdOrError
Network.getPeer(deviceId) -> peer?, error?
Network.getPeers() -> peer[]
Network.send(deviceId, action, payload) -> boolean, messageIdOrError
Network.broadcast(action, payload) -> boolean, messageIdOrError
Network.request(deviceId, action, payload, callback, timeout?) -> requestId?, error?
Network.respond(originalRequest, data, error?) -> boolean, messageIdOrError
Network.run()
Network.stop()
Network.isRunning() -> boolean
```

## Provisioning actions

The Main Server answers two actions (see `PROVISIONING.md`): `provisioning.register` (enroll a device; allowed from any sender that holds the network key) and `provisioning.status` (allowed only for registered, non-revoked devices). The Main Server's authorizer denies every other action by default. Revocation is registry-level only: it does not invalidate the shared key.

## Operational constraints

- Start `Network.run()` concurrently with application logic.
- Do not call `rednet.receive()` anywhere else while the service is running.
- Request callbacks are asynchronous; do not block waiting for them inside the Network Service callback.
- A known peer must be rediscovered if its peer record has expired.
- A successful send only confirms the local Rednet API accepted the send. Use an application-level request/response when delivery or processing confirmation matters.
- Remote application actions are denied by default. Install `Network.setAuthorizer(callback)` to allow specific sender/action combinations. This is an action gate, not a complete role system.
- Do not expose privileged actions until a complete authorization policy is in place.

## Future protocol work

- Per-device credentials and key rotation (required for effective device revocation).
- Explicit roles and action authorization.
- Durable replay protection.
- Reliable delivery, retry policy and idempotency keys.
- Group fan-out with per-device results.
- Peer cache and update package transfer.
- Protocol negotiation and controlled schema migration.
