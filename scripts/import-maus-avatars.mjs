// Run with Node 24+ and a trusted OpenMausBot checkout. The app ships only
// static geometry, face anchors and licenses. No JavaScript runs in the app.
import { readFileSync, writeFileSync, copyFileSync } from "node:fs";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { execFileSync } from "node:child_process";

const root = resolve(process.argv[2] ?? "../OpenMausBot");
const source = resolve(root, "packages/phone-protocol/src");
const output = new URL("../NotBoringNotch/components/Hermes/MausAvatars/", import.meta.url);
const load = file => import(pathToFileURL(resolve(source, file)));
const { SHAPE_BODIES, OBJECT_BODIES } = await load("object-bodies.ts");
const { CARVED_BODIES } = await load("carved-bodies.ts");
const bodies = {};
for (const [id, { body, eyes }] of Object.entries({ ...SHAPE_BODIES, ...OBJECT_BODIES })) {
    const { x, y, spacing, scale } = eyes;
    bodies[id] = {
        box: 100, parts: [{ fill: "body", d: body.path }],
        eyes: { x, y, dx: spacing / 2, w: 5.8 * scale, h: 15.95 * scale, mouth: y + 10 * scale }
    };
}
for (const [id, { parts, eyes: e, paint, bone }] of Object.entries(CARVED_BODIES)) {
    bodies[id] = {
        box: 268, paint, bone, parts,
        eyes: { x: e.cx, y: e.cy, dx: e.dx, w: e.w, h: e.h, ink: e.ink, mouthInk: e.mouthInk,
                mouth: e.mouth ? e.mouthY ?? e.cy + e.h / 2 + e.dx * 0.42 : null }
    };
}
writeFileSync(new URL("MausBodies.json", output), JSON.stringify(bodies, null, 2) + "\n");
const revision = execFileSync("git", ["-C", root, "rev-parse", "HEAD"], { encoding: "utf8" }).trim();
const notice = readFileSync(resolve(root, "NOTICE"), "utf8");
writeFileSync(new URL("MausAvatarNotices.txt", output),
    `Static avatar geometry adapted from OpenMausBot ${revision}.
The outlines and face anchors were converted to JSON for native static rendering.

${notice.split("\n\n")[0]}

${notice.split("\n\n").find(p => p.includes("Open Bot Avatar 0.3.0"))}

${readFileSync(resolve(source, "open-bot-avatar/LICENSE"), "utf8")}`);
copyFileSync(resolve(root, "LICENSE"), new URL("MausAvatarLicense.txt", output));
