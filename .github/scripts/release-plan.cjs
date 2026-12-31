// Plans a Lar Games Release on the channel the maintainer picked when they started the Release workflow.
// Adapted from lar-awake's .github/scripts/release-plan.cjs and T3 Code's
// scripts/resolve-nightly-release.ts / .github/scripts/check-nightly-release.cjs
// (https://github.com/pingdotgg/t3code).
// Copyright (c) 2026 T3 Tools Inc. MIT License; the full notice is in THIRD_PARTY_NOTICES.md.

const { execFileSync } = require('node:child_process');

const NIGHTLY_TAG = /^v(?<version>\d+\.\d+\.\d+)-nightly\.(?<date>\d{8})\.(?<run>\d+)$/;

function nightlyDate(now) {
    return now.toISOString().slice(0, 10).replaceAll('-', '');
}

// Reads CFBundleShortVersionString from an XML Info.plist without external tools.
function parseInfoPlistVersion(plistXml) {
    const match = /<key>CFBundleShortVersionString<\/key>\s*<string>(?<version>[^<]+)<\/string>/.exec(plistXml);

    if (!match) {
        throw new Error('Could not find CFBundleShortVersionString in Info.plist.');
    }

    return match.groups.version.trim();
}

// Reads the highest numeric Sparkle build version across all <item> elements using Python's
// standard-library W3C XML parser (xml.etree.ElementTree), rejecting malformed/truncated XML,
// unclosed tags, CDATA-spoofed strings, and comments.
function parseAppcastBuildVersion(appcastXml) {
    if (typeof appcastXml !== 'string' || appcastXml.trim().length === 0) {
        throw new Error('Malformed or empty appcast.xml.');
    }

    const pyScript = `
import re, sys, xml.etree.ElementTree as ET
NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
try:
    root = ET.fromstring(sys.stdin.read())
except ET.ParseError as exc:
    sys.stderr.write(f"Malformed appcast.xml: {exc}\\n")
    sys.exit(1)
if root.tag != "rss":
    sys.stderr.write(f"Unexpected root element <{root.tag}>; expected <rss>.\\n")
    sys.exit(1)
channels = root.findall("channel")
if len(channels) != 1:
    sys.stderr.write(f"Expected exactly 1 <channel> in appcast.xml, found {len(channels)}.\\n")
    sys.exit(1)
items = channels[0].findall("item")
if not items:
    sys.stderr.write("No <item> elements found in appcast.xml.\\n")
    sys.exit(1)
builds = []
for item in items:
    ver_els = item.findall(f"{{{NS}}}version")
    if len(ver_els) > 1:
        sys.stderr.write("Duplicate <sparkle:version> elements in appcast <item>.\\n")
        sys.exit(1)
    el_val = None
    if ver_els:
        if len(ver_els[0]) > 0 or ver_els[0].text is None:
            sys.stderr.write("Invalid <sparkle:version> element markup in appcast <item>.\\n")
            sys.exit(1)
        el_val = ver_els[0].text.strip()
    enc_vals = []
    for enc in item.findall("enclosure"):
        v = enc.attrib.get(f"{{{NS}}}version")
        if v is not None:
            enc_vals.append(v.strip())
    if len(enc_vals) > 1:
        sys.stderr.write("Multiple enclosure sparkle:version attributes in appcast <item>.\\n")
        sys.exit(1)
    enc_val = enc_vals[0] if enc_vals else None
    if el_val is not None and enc_val is not None and el_val != enc_val:
        sys.stderr.write(f"Mismatched sparkle:version element ({el_val}) and enclosure ({enc_val}).\\n")
        sys.exit(1)
    val = enc_val if enc_val is not None else el_val
    if val is None or not re.fullmatch(r"[0-9]+", val):
        sys.stderr.write("Missing or non-numeric sparkle:version in appcast <item>.\\n")
        sys.exit(1)
    builds.append(int(val))
print(max(builds))
`;

    try {
        const out = execFileSync('python3', ['-c', pyScript], {
            input: appcastXml,
            encoding: 'utf8',
            stdio: ['pipe', 'pipe', 'pipe'],
        }).trim();
        const parsed = Number(out);
        if (!Number.isInteger(parsed)) {
            throw new Error(`Unexpected parsed build version "${out}".`);
        }
        return parsed;
    } catch (error) {
        const stderr = error.stderr ? String(error.stderr).trim() : error.message;
        throw new Error(stderr || 'Failed to parse appcast.xml.');
    }
}

// `git ls-remote --tags` lists an annotated tag twice; the `^{}` line holds the commit.
function parseRemoteTags(text) {
    const tags = new Map();

    for (const line of text.split('\n')) {
        const match = /^(?<sha>[0-9a-f]{40})\trefs\/tags\/(?<name>.+?)(?<peeled>\^\{\})?$/.exec(line);

        if (!match) continue;

        const { sha, name, peeled } = match.groups;

        if (peeled || !tags.has(name)) tags.set(name, sha);
    }

    return [...tags].map(([name, sha]) => ({ name, sha }));
}

function isUploadedAsset(asset) {
    if (typeof asset === 'string') return asset.length > 0;
    if (!asset || typeof asset.name !== 'string' || asset.name.length === 0) return false;
    if (asset.state !== undefined && asset.state !== 'uploaded') return false;
    if (asset.size !== undefined && !(Number(asset.size) > 0)) return false;
    return true;
}

function hasCompleteReleaseAssets(release) {
    if (!release || release.draft) return false;
    const names = (release.assets || [])
        .filter(isUploadedAsset)
        .map((a) => (typeof a === 'string' ? a : a.name));
    return (
        names.some((n) => n.endsWith('.dmg')) &&
        names.some((n) => n.endsWith('.zip')) &&
        names.includes('appcast.xml') &&
        names.includes('SHA256SUMS')
    );
}

function sortedNightlies(tags) {
    const key = (tag) => {
        const { date, run } = NIGHTLY_TAG.exec(tag.name).groups;

        return [Number(date), Number(run)];
    };

    return tags
        .filter((tag) => NIGHTLY_TAG.test(tag.name))
        .sort((a, b) => {
            const [aDate, aRun] = key(a);
            const [bDate, bRun] = key(b);

            return bDate - aDate || bRun - aRun;
        });
}

// Evaluates whether uploading `tag`'s appcast to `nightly-feed` is safe (never rolls back).
// - `releases`: array of GitHub Release objects ({ tag_name, draft, assets: [{ name, state, size }] })
// - `newAppcastXml`: XML string of the candidate appcast
// - `currentFeedXml`: XML string of the currently published nightly-feed appcast, or null ONLY when confirmed absent.
function evaluateNightlyFeedUpdate({ tag, releases, newAppcastXml, currentFeedXml }) {
    const nonDraftNightlies = releases.filter(
        (r) => r && !r.draft && typeof r.tag_name === 'string' && NIGHTLY_TAG.test(r.tag_name),
    );
    const ordered = sortedNightlies(nonDraftNightlies.map((r) => ({ name: r.tag_name })));
    const newestAny = ordered[0]?.name ?? '';
    const candidate = nonDraftNightlies.find((r) => r.tag_name === tag);
    const candidateComplete = hasCompleteReleaseAssets(candidate);

    if (newestAny !== tag || !candidateComplete) {
        return {
            allow: false,
            reason: `${tag} is not the newest complete Nightly (newest tag is ${newestAny || 'none'}, complete=${candidateComplete})`,
        };
    }

    const newBuild = parseAppcastBuildVersion(newAppcastXml);
    if (currentFeedXml !== null) {
        const currentBuild = parseAppcastBuildVersion(currentFeedXml);
        if (newBuild < currentBuild) {
            return {
                allow: false,
                reason: `${tag} build ${newBuild} is older than published nightly-feed build ${currentBuild}`,
            };
        }
    }

    return { allow: true, build: newBuild };
}

// The Release builds the commit's own version, read without running its code.
function releaseVersion(sha, { isOnMain, versionAt }) {
    if (!isOnMain(sha))
        throw new Error(`Commit ${sha.slice(0, 12)} is not on main; a Release builds only commits on main.`);

    const version = versionAt(sha);

    if (!/^\d+\.\d+\.\d+$/.test(version)) {
        throw new Error(`The app version "${version}" at ${sha.slice(0, 12)} must be x.y.z.`);
    }

    return version;
}

// ciRun is CI's latest run for headSha on a push to main, or null when there is none.
// releasesByTag (optional): Map/object of tag -> { draft, assets: (string | { name, state, size })[] }
// nightlyFeedSynced (optional): boolean indicating whether nightly-feed already matches existing Nightly's appcast.
function planNightly({ headSha: sha, ciRun, runNumber, date, tags, isOnMain, versionAt, releasesByTag, nightlyFeedSynced }) {
    const short = sha.slice(0, 12);
    const nightlies = sortedNightlies(tags);
    const existing = nightlies.find((tag) => tag.sha === sha);

    if (existing) {
        if (releasesByTag) {
            const release = releasesByTag[existing.name];
            if (!hasCompleteReleaseAssets(release)) {
                throw new Error(
                    `Nightly tag ${existing.name} on ${short} exists but its GitHub Release assets are incomplete; delete or repair ${existing.name} before retrying.`,
                );
            }
            const isNewestNightly = nightlies[0]?.name === existing.name;
            if (nightlyFeedSynced === false && isNewestNightly) {
                return {
                    publish: false,
                    refreshFeed: true,
                    tag: existing.name,
                    sha,
                    reason: `commit ${short} already has latest Nightly ${existing.name}, refreshing nightly-feed`,
                };
            }
        }
        return {
            publish: false,
            refreshFeed: false,
            reason: `commit ${short} already has Nightly ${existing.name}; nothing to publish`,
        };
    }

    if (ciRun?.status !== 'completed') throw new Error(`CI has not finished on ${short}; try again when it has.`);

    if (ciRun.conclusion !== 'success') throw new Error(`CI failed on ${short}; fix main before a Nightly.`);

    const maxExistingRun = nightlies.reduce((max, tag) => {
        const run = Number(NIGHTLY_TAG.exec(tag.name).groups.run);
        return Math.max(max, run);
    }, 0);
    if (!Number.isInteger(runNumber) || runNumber <= maxExistingRun) {
        throw new Error(
            `Run number ${runNumber} is not newer than existing Nightly build ${maxExistingRun}; start a fresh workflow run instead of rerunning an older one.`,
        );
    }

    const version = releaseVersion(sha, { isOnMain, versionAt });
    const nightlyVersion = `${version}-nightly.${date}.${runNumber}`;

    return {
        publish: true,
        refreshFeed: false,
        channel: 'nightly',
        version: nightlyVersion,
        buildNumber: String(runNumber),
        tag: `v${nightlyVersion}`,
        sha,
        prerelease: true,
        makeLatest: false,
        feed: 'appcast.xml',
    };
}

function planStable({ runNumber, tags, isOnMain, versionAt, releasesByTag }) {
    const nightlies = sortedNightlies(tags);
    const latest = nightlies[0];

    if (!latest) throw new Error('There is no Nightly yet; a Stable Release rebuilds the latest Nightly commit.');

    if (releasesByTag && !hasCompleteReleaseAssets(releasesByTag[latest.name])) {
        throw new Error(
            `Latest Nightly ${latest.name} does not have a complete GitHub Release (.dmg, .zip, appcast.xml, SHA256SUMS); publish a complete Nightly before promoting Stable.`,
        );
    }

    const version = releaseVersion(latest.sha, { isOnMain, versionAt });
    const tag = `v${version}`;

    if (tags.some((t) => t.name === tag)) {
        throw new Error(
            `${tag} already exists; bump CFBundleShortVersionString in LarGames/Info.plist, merge it and start its Nightly before a new Stable Release.`,
        );
    }

    return {
        publish: true,
        refreshFeed: false,
        channel: 'stable',
        version,
        buildNumber: String(runNumber),
        tag,
        sha: latest.sha,
        prerelease: false,
        makeLatest: true,
        feed: 'appcast.xml',
    };
}

function planRelease(input) {
    if (input.channel === 'nightly') return planNightly(input);

    if (input.channel === 'stable') return planStable(input);

    throw new Error(`There is no ${input.channel} channel; pick nightly or stable.`);
}

function outputLines(plan) {
    const entries = plan.publish
        ? [
              ['publish', true],
              ['refresh_feed', false],
              ['channel', plan.channel],
              ['version', plan.version],
              ['build_number', plan.buildNumber],
              ['tag', plan.tag],
              ['sha', plan.sha],
              ['prerelease', plan.prerelease],
              ['make_latest', plan.makeLatest],
              ['feed', plan.feed],
          ]
        : [
              ['publish', false],
              ['refresh_feed', Boolean(plan.refreshFeed)],
              ...(plan.tag ? [['tag', plan.tag]] : []),
              ...(plan.sha ? [['sha', plan.sha]] : []),
              ['reason', plan.reason],
          ];

    return entries.map(([key, value]) => `${key}=${value}\n`).join('');
}

function loadReleasesMap(env, fs) {
    if (env.RELEASES_JSON_PATH) {
        return JSON.parse(fs.readFileSync(env.RELEASES_JSON_PATH, 'utf8'));
    }
    if (env.RELEASES_JSON) {
        return JSON.parse(env.RELEASES_JSON);
    }
    return undefined;
}

module.exports = {
    nightlyDate,
    parseInfoPlistVersion,
    parseAppcastBuildVersion,
    parseRemoteTags,
    hasCompleteReleaseAssets,
    sortedNightlies,
    evaluateNightlyFeedUpdate,
    loadReleasesMap,
    planRelease,
    outputLines,
};

if (require.main === module) {
    const fs = require('node:fs');
    const { env } = process;

    if (process.argv[2] === '--check-feed') {
        const [, , , tag, releasesPath, newAppcastPath, currentFeedPath] = process.argv;
        try {
            const releases = JSON.parse(fs.readFileSync(releasesPath, 'utf8'));
            const newAppcastXml = fs.readFileSync(newAppcastPath, 'utf8');
            const currentFeedXml =
                currentFeedPath && currentFeedPath !== 'NONE' ? fs.readFileSync(currentFeedPath, 'utf8') : null;
            const decision = evaluateNightlyFeedUpdate({ tag, releases, newAppcastXml, currentFeedXml });
            if (!decision.allow) {
                console.log(`::notice::Skipping nightly-feed update: ${decision.reason}`);
                process.exit(2);
            }
            console.log(`allow=true (build ${decision.build})`);
            process.exit(0);
        } catch (error) {
            console.error(`::error::${error.message}`);
            process.exit(1);
        }
    }

    let plan;

    try {
        const releasesByTag = loadReleasesMap(env, fs);
        const nightlyFeedSynced =
            env.NIGHTLY_FEED_SYNCED === undefined || env.NIGHTLY_FEED_SYNCED === ''
                ? undefined
                : env.NIGHTLY_FEED_SYNCED === 'true';

        plan = planRelease({
            channel: env.CHANNEL,
            headSha: env.HEAD_SHA,
            ciRun: JSON.parse(env.CI_RUN || 'null'),
            runNumber: Number(env.GITHUB_RUN_NUMBER),
            date: nightlyDate(new Date()),
            releasesByTag,
            nightlyFeedSynced,
            isOnMain: (sha) => {
                try {
                    execFileSync('git', ['merge-base', '--is-ancestor', sha, 'origin/main'], { stdio: 'ignore' });

                    return true;
                } catch {
                    return false;
                }
            },
            versionAt: (sha) =>
                parseInfoPlistVersion(execFileSync('git', ['show', `${sha}:${process.argv[2]}`], { encoding: 'utf8' })),
            tags: parseRemoteTags(fs.readFileSync(0, 'utf8')),
        });
    } catch (error) {
        console.error(`::error::${error.message}`);
        process.exit(1);
    }

    if (!plan.publish) console.log(`::notice::${plan.reason}`);

    const lines = outputLines(plan);

    process.stdout.write(lines);

    if (env.GITHUB_OUTPUT) fs.appendFileSync(env.GITHUB_OUTPUT, lines);
}
