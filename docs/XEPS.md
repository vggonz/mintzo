# Standards (XEPs) and status

Legend: ⬜ pending · 🟨 in progress · ✅ done

| Area | XEP / RFC | Source | Status |
|---|---|---|---|
| XMPP core | RFC 6120/6121, SASL SCRAM-SHA-256/512, DirectTLS 0368 + STARTTLS | Martin | 🟨 awaiting device test |
| Stream Management | 0198 | Martin | 🟨 awaiting device test |
| Client State Indication | 0352 | Martin | 🟨 awaiting device test |
| Message Carbons | 0280 | Martin | ⬜ |
| Message Archive Management (MAM) | 0313 | Martin | ⬜ |
| Disco / Caps / PEP | 0030 / 0115 / 0163 | Martin | 🟨 disco + caps awaiting device test; PEP ⬜ |
| Ping / Software Version | 0199 / 0092 | Martin | 🟨 awaiting device test |
| Stable IDs | 0359 | Martin | ⬜ |
| Chat states | 0085 | Martin | ⬜ |
| Receipts / markers | 0184 / 0333 | Martin | ⬜ |
| Avatars | 0084 / 0292 | Martin | ⬜ |
| MUC | 0045 | Martin | ⬜ |
| Bookmarks | 0402 | Martin | ⬜ |
| Direct invitations | 0249 | Martin | ⬜ |
| occupant-id | 0421 | Custom | ⬜ |
| **Reactions** | **0444** (+ hints 0334) | **Custom** | ⬜ |
| **OMEMO** | **0384 v0.3 (legacy)** | MartinOMEMO + custom stores | ⬜ |
| **HTTP Upload** | **0363** + OOB 0066 | Martin | ⬜ |
| Encrypted files | `aesgcm://` | Custom | ⬜ |
| **Calls** | **Jingle 0166, RTP 0167, ICE-UDP 0176, DTLS-SRTP 0320** | Martin + WebRTC | ⬜ |
| Call initiation | JMI 0353 | Martin | ⬜ |
| STUN/TURN | External Service Discovery 0215 | Custom | ⬜ |
| Push | 0357 | Martin + fpush (server) | ⬜ (activation blocked: paid account) |
| Optional | Replies 0461 + 0428, corrections 0308, retraction 0424, OMEMO 2 | — | ⬜ |

## Notes

- **Reactions and OMEMO:** with legacy OMEMO the reaction stanza (0444) travels unencrypted (metadata only: emoji + message id).
- **Interoperability targets:** Conversations, Monal, Dino, Gajim; test server: Snikket (Prosody + coturn).
