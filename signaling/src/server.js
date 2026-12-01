// Logic Collab signaling relay.
//
// Pairs at most one host + one guest per room code and forwards SDP offers,
// answers and ICE candidates between them. Stateless otherwise; no media.
//
// Message format matches Swift's synthesized Codable for `SignalMessage`, e.g.
//   {"join":{"room":"K7Q-M2X","role":"host"}}
//   {"offer":{"sdp":"...","channel":"daw"}}

import { WebSocketServer } from "ws";

const PORT = Number(process.env.PORT ?? 8787);

// Optional TURN, sent to clients on join. Use coturn or a hosted TURN service.
//   TURN_URLS="turn:turn.example.com:3478?transport=udp,turns:turn.example.com:5349"
const ICE_SERVERS = [
  { urls: ["stun:stun.l.google.com:19302", "stun:stun.cloudflare.com:3478"] },
  ...(process.env.TURN_URLS
    ? [{
        urls: process.env.TURN_URLS.split(","),
        username: process.env.TURN_USERNAME,
        credential: process.env.TURN_CREDENTIAL,
      }]
    : []),
];

/** @type {Map<string, {host?: import("ws").WebSocket, guest?: import("ws").WebSocket}>} */
const rooms = new Map();
const ROOM_RE = /^[A-Z2-9]{3}-[A-Z2-9]{3}$/;

const send = (ws, obj) => ws?.readyState === 1 && ws.send(JSON.stringify(obj));

const wss = new WebSocketServer({ port: PORT, maxPayload: 256 * 1024 });

wss.on("connection", (ws) => {
  let room = null;
  let role = null;

  ws.on("message", (raw) => {
    let msg;
    try { msg = JSON.parse(raw.toString()); } catch { return; }

    if (msg.join) {
      const { room: code, role: r } = msg.join;
      if (!ROOM_RE.test(code) || (r !== "host" && r !== "guest")) {
        return send(ws, { error: { _0: "invalid room or role" } });
      }
      const entry = rooms.get(code) ?? {};
      if (entry[r]) return send(ws, { error: { _0: `room already has a ${r}` } });
      entry[r] = ws;
      rooms.set(code, entry);
      room = code;
      role = r;

      send(ws, { iceServers: { _0: ICE_SERVERS } });
      const other = entry[r === "host" ? "guest" : "host"];
      if (other) {
        send(other, { peerJoined: { role: r } });
        send(ws, { peerJoined: { role: r === "host" ? "guest" : "host" } });
      }
      return;
    }

    // Relay everything else verbatim to the other peer.
    if (!room) return;
    const entry = rooms.get(room);
    send(entry?.[role === "host" ? "guest" : "host"], msg);
  });

  ws.on("close", () => {
    if (!room) return;
    const entry = rooms.get(room);
    if (!entry) return;
    delete entry[role];
    send(entry[role === "host" ? "guest" : "host"], { peerLeft: {} });
    if (!entry.host && !entry.guest) rooms.delete(room);
  });
});

console.log(`signaling listening on ws://0.0.0.0:${PORT}`);
