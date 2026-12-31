import { Session } from "../../src/session.ts";

Session.prototype.handle = async () => {
  throw Object.assign(new Error("private-content"), { stack: 1 });
};
await import("../../src/main.ts");
