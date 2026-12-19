.pragma library

// Parses `docker system df -v --format '{{json .}}'` and `docker stats --no-stream --format '{{json .}}'`.
// Kept free of QML so test/docker.test.mjs can run it under node.

const UNITS = { "B": 1, "kB": 1e3, "KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12,
                "KiB": 1024, "MiB": 1024 ** 2, "GiB": 1024 ** 3, "TiB": 1024 ** 4 };

// "48.02MB" -> 48020000; anything unparseable -> 0
function parseSize(text) {
    const m = /([\d.]+)\s*([kKMGT]?i?B)/.exec(text || "");
    return m ? parseFloat(m[1]) * (UNITS[m[2]] || 1) : 0;
}

function formatSize(bytes) {
    if (!bytes) return "0 B";
    const units = ["B", "kB", "MB", "GB", "TB"];
    let i = 0;
    while (bytes >= 1000 && i < units.length - 1) { bytes /= 1000; i++; }
    return (i === 0 || bytes >= 100 ? Math.round(bytes) : bytes.toFixed(1)) + " " + units[i];
}

function splitList(text) {
    return (text || "").split(",").map(s => s.trim()).filter(s => s && s !== "N/A");
}

function parseSystemDf(json) {
    const df = JSON.parse(json);
    const containers = (df.Containers || []).map(c => ({
        id: c.ID.slice(0, 12),
        name: c.Names,
        image: c.Image,
        state: c.State,
        status: c.Status,
        health: c.HealthStatus || "none",
        ports: c.Ports || "",
        project: (/com\.docker\.compose\.project=([^,]+)/.exec(c.Labels || "") || [])[1] || "",
        mounts: splitList(c.Mounts),
        running: c.State === "running"
    }));
    const images = (df.Images || []).map(i => {
        const dangling = i.Repository === "<none>";
        return {
            id: i.ID.replace("sha256:", "").slice(0, 12),
            ref: dangling ? "<none>" : i.Repository + ":" + i.Tag,
            size: parseSize(i.Size),
            unique: parseSize(i.UniqueSize || i.Size),  // what removing it actually frees; layers are shared
            created: i.CreatedSince,
            containers: parseInt(i.Containers) || 0,
            dangling: dangling
        };
    });
    const volumes = (df.Volumes || []).map(v => ({
        name: v.Name,
        size: parseSize(v.Size),
        links: parseInt(v.Links) || 0,
        anonymous: /^[0-9a-f]{64}$/.test(v.Name),
        users: containers.filter(c => c.mounts.includes(v.Name)).map(c => c.name)
    }));
    return { containers, images, volumes };
}

// One JSON object per line -> { name: { cpu: percent, mem: percent, memText } }
function parseStats(text) {
    const out = {};
    for (const line of (text || "").split("\n")) {
        if (!line.trim()) continue;
        try {
            const s = JSON.parse(line);
            out[s.Name] = { cpu: parseFloat(s.CPUPerc) || 0, mem: parseFloat(s.MemPerc) || 0, memText: (s.MemUsage || "").split(" / ")[0] };
        } catch (e) {}
    }
    return out;
}

function sum(list, key) {
    return list.reduce((a, x) => a + x[key || "size"], 0);
}

if (typeof module !== "undefined") module.exports = { parseSize, formatSize, parseSystemDf, parseStats, sum };
