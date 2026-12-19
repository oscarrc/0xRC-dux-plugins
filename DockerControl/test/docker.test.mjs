// Run: node DockerControl/test/docker.test.mjs [file with `docker system df -v --format '{{json .}}'` output]
import { readFileSync } from "node:fs";
import vm from "node:vm";
import assert from "node:assert/strict";

const src = readFileSync(new URL("../docker.js", import.meta.url), "utf8").replace(".pragma library", "");
const ctx = { module: { exports: {} } };
vm.runInNewContext(src, ctx);
const d = ctx.module.exports;

assert.equal(d.parseSize("48.02MB"), 48.02e6);
assert.equal(d.parseSize("12MiB"), 12 * 1024 ** 2);
assert.equal(d.parseSize("0B"), 0);
assert.equal(d.parseSize("N/A"), 0);
assert.equal(d.formatSize(990e6), "990 MB");
assert.equal(d.formatSize(1.234e9), "1.2 GB");
assert.equal(d.formatSize(0), "0 B");

const df = JSON.stringify({
    Containers: [{ ID: "a".repeat(64), Names: "web", Image: "nginx:1", State: "running", Status: "Up 2h", HealthStatus: "unhealthy",
                   Ports: "0.0.0.0:80->80/tcp", Labels: "x=1,com.docker.compose.project=shop,y=2", Mounts: "shop_data,N/A" }],
    Images: [{ ID: "sha256:" + "b".repeat(64), Repository: "<none>", Tag: "<none>", Size: "1.5GB", UniqueSize: "1.2GB", CreatedSince: "2 days ago", Containers: "0" },
             { ID: "sha256:" + "c".repeat(64), Repository: "nginx", Tag: "1", Size: "190MB", CreatedSince: "1 week ago", Containers: "1" }],
    Volumes: [{ Name: "shop_data", Size: "10MB", Links: "1" }, { Name: "e".repeat(64), Size: "5MB", Links: "0" }]
});
const p = d.parseSystemDf(df);
assert.equal(p.containers[0].project, "shop");
assert.equal(p.containers[0].id.length, 12);
assert.deepEqual([...p.containers[0].mounts], ["shop_data"]);
assert.equal(p.images[0].dangling, true);
assert.equal(p.images[1].ref, "nginx:1");
assert.equal(p.images[1].containers, 1);
assert.deepEqual([...p.volumes[0].users], ["web"]);
assert.equal(p.volumes[1].anonymous, true);
assert.equal(d.sum(p.images), 1.69e9);
assert.equal(p.images[0].unique, 1.2e9);
assert.equal(d.sum(p.images, "unique"), 1.39e9);

const st = d.parseStats('{"Name":"web","CPUPerc":"12.5%","MemPerc":"3.1%","MemUsage":"512MiB / 16GiB"}\n\n');
assert.equal(st.web.cpu, 12.5);
assert.equal(st.web.memText, "512MiB");

if (process.argv[2]) {
    const r = d.parseSystemDf(readFileSync(process.argv[2], "utf8"));
    console.log(`real df: ${r.containers.length} containers, ${r.images.length} images (${d.formatSize(d.sum(r.images, "unique"))} unique), ${r.volumes.length} volumes (${d.formatSize(d.sum(r.volumes))})`);
}
console.log("docker.js: all assertions passed");
