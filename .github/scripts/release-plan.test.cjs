const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { test } = require('node:test');
const {
    nightlyDate,
    parseInfoPlistVersion,
    parseAppcastBuildVersion,
    parseRemoteTags,
    hasCompleteReleaseAssets,
    evaluateNightlyFeedUpdate,
    loadReleasesMap,
    planRelease,
    outputLines,
} = require('./release-plan.cjs');

const HEAD = 'a'.repeat(40);
const COMPLETE_RELEASE = {
    draft: false,
    assets: [
        { name: 'lar-games-0.1.0-arm64.dmg', state: 'uploaded', size: 1800000 },
        { name: 'lar-games-0.1.0-arm64.zip', state: 'uploaded', size: 1400000 },
        { name: 'appcast.xml', state: 'uploaded', size: 1200 },
        { name: 'SHA256SUMS', state: 'uploaded', size: 220 },
    ],
};

function ciRun(overrides = {}) {
    return { status: 'completed', conclusion: 'success', ...overrides };
}

function git({ versions = {}, offMain = [] } = {}) {
    return {
        isOnMain: (sha) => !offMain.includes(sha),
        versionAt: (sha) => versions[sha] ?? '0.1.0',
    };
}

function nightly(run = ciRun(), tags = [], gitState, extra = {}) {
    return planRelease({
        channel: 'nightly',
        headSha: HEAD,
        ciRun: run,
        runNumber: 57,
        date: '20261023',
        tags,
        ...git(gitState),
        ...extra,
    });
}

function stable(tags, gitState, extra = {}) {
    return planRelease({ channel: 'stable', runNumber: 60, date: '20261024', tags, ...git(gitState), ...extra });
}

test('reads CFBundleShortVersionString from Info.plist XML', () => {
    const plist = `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
    <key>CFBundleShortVersionString</key>
    <string>0.2.3</string>
</dict>
</plist>`;
    assert.equal(parseInfoPlistVersion(plist), '0.2.3');
    assert.throws(() => parseInfoPlistVersion('<plist><dict></dict></plist>'), /CFBundleShortVersionString/);
});

test("publishes a Nightly of main's head", () => {
    assert.deepEqual(nightly(), {
        publish: true,
        refreshFeed: false,
        channel: 'nightly',
        version: '0.1.0-nightly.20261023.57',
        buildNumber: '57',
        tag: 'v0.1.0-nightly.20261023.57',
        sha: HEAD,
        prerelease: true,
        makeLatest: false,
        feed: 'appcast.xml',
    });
});

test('dates a Nightly by its UTC day', () => {
    assert.equal(nightlyDate(new Date('2026-10-23T23:59:59Z')), '20261023');
    assert.equal(nightlyDate(new Date('2026-01-02T00:00:00Z')), '20260102');
});

test('a Nightly fails when CI failed on the head', () => {
    for (const conclusion of ['failure', 'cancelled', 'timed_out']) {
        assert.throws(
            () => nightly(ciRun({ conclusion })),
            /^Error: CI failed on aaaaaaaaaaaa; fix main before a Nightly\.$/,
        );
    }
});

test('a Nightly fails when CI has not finished on the head', () => {
    for (const run of [
        null,
        ciRun({ status: 'in_progress', conclusion: null }),
        ciRun({ status: 'queued', conclusion: null }),
    ]) {
        assert.throws(() => nightly(run), /^Error: CI has not finished on aaaaaaaaaaaa; try again when it has\.$/);
    }
});

test('skips a head that already has a complete synced Nightly', () => {
    const plan = nightly(
        ciRun(),
        [{ name: 'v0.1.0-nightly.20261023.56', sha: HEAD }],
        undefined,
        {
            releasesByTag: { 'v0.1.0-nightly.20261023.56': COMPLETE_RELEASE },
            nightlyFeedSynced: true,
        },
    );

    assert.equal(plan.publish, false);
    assert.equal(plan.refreshFeed, false);
    assert.match(plan.reason, /already has Nightly v0\.1\.0-nightly\.20261023\.56/);
});

test('refreshes nightly-feed when the latest Nightly is complete but the rolling feed was stranded', () => {
    const plan = nightly(
        ciRun(),
        [{ name: 'v0.1.0-nightly.20261023.56', sha: HEAD }],
        undefined,
        {
            releasesByTag: { 'v0.1.0-nightly.20261023.56': COMPLETE_RELEASE },
            nightlyFeedSynced: false,
        },
    );

    assert.equal(plan.publish, false);
    assert.equal(plan.refreshFeed, true);
    assert.equal(plan.tag, 'v0.1.0-nightly.20261023.56');
    assert.equal(plan.sha, HEAD);
});

test('retrying an older Nightly never rolls back nightly-feed', () => {
    const newerSha = 'b'.repeat(40);
    const plan = nightly(
        ciRun(),
        [
            { name: 'v0.1.0-nightly.20261023.56', sha: HEAD },
            { name: 'v0.1.0-nightly.20261024.58', sha: newerSha },
        ],
        undefined,
        {
            releasesByTag: {
                'v0.1.0-nightly.20261023.56': COMPLETE_RELEASE,
                'v0.1.0-nightly.20261024.58': COMPLETE_RELEASE,
            },
            nightlyFeedSynced: false,
        },
    );

    assert.equal(plan.publish, false);
    assert.equal(plan.refreshFeed, false);
});

test('a Nightly refuses to publish with a run number not newer than existing Nightlies', () => {
    assert.throws(
        () => nightly(ciRun(), [{ name: 'v0.1.0-nightly.20261022.57', sha: 'b'.repeat(40) }]),
        /Run number 57 is not newer than existing Nightly build 57/,
    );
    assert.throws(
        () =>
            planRelease({
                channel: 'nightly',
                headSha: HEAD,
                ciRun: ciRun(),
                runNumber: Number.NaN,
                date: '20261023',
                tags: [],
                ...git(),
            }),
        /Run number NaN is not newer/,
    );
});

test('parses Sparkle 2 element and legacy attribute build numbers from appcast XML', () => {
    const ns = 'xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"';
    const sparkle2Xml = `<?xml version="1.0" encoding="utf-8"?><rss version="2.0" ${ns}><channel><!-- <sparkle:version>999</sparkle:version> --><item><description><![CDATA[<sparkle:version>58</sparkle:version>]]></description><sparkle:version>60</sparkle:version><enclosure url="x" length="1"/></item><item><sparkle:version>56</sparkle:version></item></channel></rss>`;
    const legacyXml = `<rss version="2.0" ${ns}><channel><item><enclosure url="x" sparkle:version="42"/></item></channel></rss>`;
    const truncatedXml = `<rss version="2.0" ${ns}><channel><item><sparkle:version>58</sparkle:version></item>`;
    const unclosedItemXml = `<rss version="2.0" ${ns}><channel><item><sparkle:version>56</sparkle:version></item><item><sparkle:version>60</sparkle:version></channel></rss>`;
    const childMarkupXml = `<rss version="2.0" ${ns}><channel><item><sparkle:version>5<em/>8</sparkle:version></item></channel></rss>`;
    const twoChannelsXml = `<rss version="2.0" ${ns}><channel><item><sparkle:version>56</sparkle:version></item></channel><channel><item><sparkle:version>60</sparkle:version></item></channel></rss>`;
    assert.equal(parseAppcastBuildVersion(sparkle2Xml), 60);
    assert.equal(parseAppcastBuildVersion(legacyXml), 42);
    assert.throws(() => parseAppcastBuildVersion(`<rss version="2.0" ${ns}><channel></channel></rss>`), /No <item>/);
    assert.throws(() => parseAppcastBuildVersion(truncatedXml), /Malformed appcast\.xml/);
    assert.throws(() => parseAppcastBuildVersion(unclosedItemXml), /Malformed appcast\.xml/);
    assert.throws(() => parseAppcastBuildVersion(childMarkupXml), /Invalid <sparkle:version>/);
    assert.throws(() => parseAppcastBuildVersion(twoChannelsXml), /Expected exactly 1 <channel>/);
});

test('evaluateNightlyFeedUpdate blocks rollback across deleted or incomplete newer Nightlies', () => {
    const makeAppcast = (build) =>
        `<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item><sparkle:version>${build}</sparkle:version></item></channel></rss>`;
    const r57 = { tag_name: 'v0.1.0-nightly.20261023.57', ...COMPLETE_RELEASE };
    const r58Incomplete = {
        tag_name: 'v0.1.0-nightly.20261024.58',
        draft: false,
        assets: [{ name: 'appcast.xml', state: 'uploaded', size: 100 }],
    };

    // Blocked when newer release is mid-upload/incomplete
    assert.equal(
        evaluateNightlyFeedUpdate({
            tag: r57.tag_name,
            releases: [r57, r58Incomplete],
            newAppcastXml: makeAppcast(57),
            currentFeedXml: null,
        }).allow,
        false,
    );

    // Blocked when newer release was deleted/drafted but published feed already serves build 58
    const blockedByFeed = evaluateNightlyFeedUpdate({
        tag: r57.tag_name,
        releases: [r57],
        newAppcastXml: makeAppcast(57),
        currentFeedXml: makeAppcast(58),
    });
    assert.equal(blockedByFeed.allow, false);
    assert.match(blockedByFeed.reason, /build 57 is older than published nightly-feed build 58/);

    // Allowed when newest complete Nightly and >= current feed build (or feed absent)
    assert.equal(
        evaluateNightlyFeedUpdate({
            tag: r57.tag_name,
            releases: [r57],
            newAppcastXml: makeAppcast(57),
            currentFeedXml: makeAppcast(56),
        }).allow,
        true,
    );
    assert.equal(
        evaluateNightlyFeedUpdate({
            tag: r57.tag_name,
            releases: [r57],
            newAppcastXml: makeAppcast(57),
            currentFeedXml: null,
        }).allow,
        true,
    );
});

test('rejects starter or zero-byte assets as incomplete releases', () => {
    const starterZip = {
        draft: false,
        assets: [
            { name: 'lar-games-0.1.0-arm64.dmg', state: 'uploaded', size: 1800000 },
            { name: 'lar-games-0.1.0-arm64.zip', state: 'starter', size: 0 },
            { name: 'appcast.xml', state: 'uploaded', size: 1200 },
            { name: 'SHA256SUMS', state: 'uploaded', size: 220 },
        ],
    };
    const zeroByteDmg = {
        draft: false,
        assets: [
            { name: 'lar-games-0.1.0-arm64.dmg', state: 'uploaded', size: 0 },
            { name: 'lar-games-0.1.0-arm64.zip', state: 'uploaded', size: 1400000 },
            { name: 'appcast.xml', state: 'uploaded', size: 1200 },
            { name: 'SHA256SUMS', state: 'uploaded', size: 220 },
        ],
    };
    assert.equal(hasCompleteReleaseAssets(starterZip), false);
    assert.equal(hasCompleteReleaseAssets(zeroByteDmg), false);
    assert.throws(
        () =>
            stable([{ name: 'v0.1.0-nightly.20261023.56', sha: HEAD }], undefined, {
                releasesByTag: { 'v0.1.0-nightly.20261023.56': starterZip },
            }),
        /does not have a complete GitHub Release/,
    );
});

test('loads releases map cleanly from RELEASES_JSON_PATH file', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'release-plan-'));
    try {
        const file = path.join(dir, 'releases.json');
        fs.writeFileSync(file, JSON.stringify({ 'v0.1.0-nightly.20261023.56': COMPLETE_RELEASE }, null, 2));
        const loaded = loadReleasesMap({ RELEASES_JSON_PATH: file }, fs);
        assert.deepEqual(loaded, { 'v0.1.0-nightly.20261023.56': COMPLETE_RELEASE });
    } finally {
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

test('fails a Nightly retry when an existing tag has incomplete release assets', () => {
    assert.throws(
        () =>
            nightly(
                ciRun(),
                [{ name: 'v0.1.0-nightly.20261023.56', sha: HEAD }],
                undefined,
                { releasesByTag: { 'v0.1.0-nightly.20261023.56': { draft: false, assets: ['SHA256SUMS'] } } },
            ),
        /assets are incomplete/,
    );
});

test('publishes a Nightly when only a Stable Release tag points at the commit', () => {
    assert.equal(nightly(ciRun(), [{ name: 'v0.0.9', sha: HEAD }]).publish, true);
});

test('a Stable Release rebuilds the latest complete Nightly commit', () => {
    const plan = stable(
        [
            { name: 'v0.0.9', sha: 'f'.repeat(40) },
            { name: 'v0.1.0-nightly.20261023.9', sha: 'b'.repeat(40) },
            { name: 'v0.1.0-nightly.20261023.10', sha: 'c'.repeat(40) },
            { name: 'v0.1.0-nightly.20261022.58', sha: 'd'.repeat(40) },
        ],
        undefined,
        { releasesByTag: { 'v0.1.0-nightly.20261023.10': COMPLETE_RELEASE } },
    );

    assert.deepEqual(plan, {
        publish: true,
        refreshFeed: false,
        channel: 'stable',
        version: '0.1.0',
        buildNumber: '60',
        tag: 'v0.1.0',
        sha: 'c'.repeat(40),
        prerelease: false,
        makeLatest: true,
        feed: 'appcast.xml',
    });
});

test('a Stable Release rejects a bare or incomplete Nightly tag', () => {
    assert.equal(hasCompleteReleaseAssets(COMPLETE_RELEASE), true);
    assert.equal(hasCompleteReleaseAssets({ draft: true, assets: COMPLETE_RELEASE.assets }), false);
    assert.throws(
        () =>
            stable([{ name: 'v0.1.0-nightly.20261023.10', sha: 'c'.repeat(40) }], undefined, {
                releasesByTag: {},
            }),
        /does not have a complete GitHub Release/,
    );
});

test('a Stable Release fails when its tag exists', () => {
    const tags = [
        { name: 'v0.1.0-nightly.20261023.57', sha: HEAD },
        { name: 'v0.1.0', sha: HEAD },
    ];

    assert.throws(
        () => stable(tags),
        /v0\.1\.0 already exists.*bump CFBundleShortVersionString in LarGames\/Info\.plist, merge it and start its Nightly/,
    );
});

test('a Stable Release fails without a Nightly', () => {
    assert.throws(() => stable([]), /no Nightly/);
});

test('a Nightly takes the version of the commit it builds', () => {
    assert.equal(nightly(ciRun(), [], { versions: { [HEAD]: '0.2.0' } }).version, '0.2.0-nightly.20261023.57');
});

test('a Stable Release takes the version of the Nightly commit it rebuilds', () => {
    const sha = 'b'.repeat(40);
    const plan = stable([{ name: 'v0.1.0-nightly.20261023.9', sha }], { versions: { [sha]: '0.2.0' } });

    assert.equal(plan.version, '0.2.0');
    assert.equal(plan.tag, 'v0.2.0');
});

test('a Stable Release fails when the latest Nightly commit is not on main', () => {
    const sha = 'b'.repeat(40);

    assert.throws(
        () => stable([{ name: 'v0.1.0-nightly.20261023.9', sha }], { offMain: [sha] }),
        /bbbbbbbbbbbb is not on main/,
    );
});

test('a Nightly fails when its commit is not on main', () => {
    assert.throws(() => nightly(ciRun(), [], { offMain: [HEAD] }), /is not on main/);
});

test('a head with a Nightly reads nothing from git', () => {
    const plan = planRelease({
        channel: 'nightly',
        headSha: HEAD,
        ciRun: ciRun(),
        tags: [{ name: 'v0.1.0-nightly.20261023.56', sha: HEAD }],
        isOnMain: () => assert.fail('checked main'),
        versionAt: () => assert.fail('read the version'),
    });

    assert.equal(plan.publish, false);
});

test('rejects a version that is not x.y.z', () => {
    assert.throws(() => nightly(ciRun(), [], { versions: { [HEAD]: '0.1.0-beta' } }), /0\.1\.0-beta/);
});

test('rejects other channels', () => {
    assert.throws(() => planRelease({ channel: 'preview', tags: [] }), /preview/);
});

test('reads tags and their commits from git ls-remote, peeling annotated tags', () => {
    const text = [
        `${'1'.repeat(40)}\trefs/tags/v0.1.0-nightly.20261023.57`,
        `${'2'.repeat(40)}\trefs/tags/v0.1.0`,
        `${'3'.repeat(40)}\trefs/tags/v0.1.0^{}`,
        '',
    ].join('\n');

    assert.deepEqual(parseRemoteTags(text), [
        { name: 'v0.1.0-nightly.20261023.57', sha: '1'.repeat(40) },
        { name: 'v0.1.0', sha: '3'.repeat(40) },
    ]);
});

test('writes the plan as GITHUB_OUTPUT lines', () => {
    assert.equal(
        outputLines({ publish: false, refreshFeed: false, reason: 'nothing to do' }),
        'publish=false\nrefresh_feed=false\nreason=nothing to do\n',
    );
    assert.equal(
        outputLines({ publish: false, refreshFeed: true, tag: 'v0.1.0-nightly.20261023.57', sha: HEAD, reason: 'refresh' }),
        `publish=false\nrefresh_feed=true\ntag=v0.1.0-nightly.20261023.57\nsha=${HEAD}\nreason=refresh\n`,
    );
    assert.equal(
        outputLines(nightly()),
        [
            'publish=true',
            'refresh_feed=false',
            'channel=nightly',
            'version=0.1.0-nightly.20261023.57',
            'build_number=57',
            'tag=v0.1.0-nightly.20261023.57',
            `sha=${HEAD}`,
            'prerelease=true',
            'make_latest=false',
            'feed=appcast.xml',
            '',
        ].join('\n'),
    );
});
