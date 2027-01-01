import { Session } from "../../src/session.ts";

Session.prototype.handle = async ({ command }) => {
  throw new TypeError(JSON.stringify(command));
};
await import("../../src/main.ts");
