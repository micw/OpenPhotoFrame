'use strict';

const assert = require('node:assert/strict');
const {after, test} = require('node:test');
const {execFileSync} = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {publish, validate, plan} = require('./publish_dev.cjs');

// Use a real isolated graph: A -> B -> C, with D branching from A.
const original = process.cwd();
const root = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'opf-publish-'));
after(() => {
  process.chdir(original);
  assert.equal(fs.realpathSync(root), root);
  assert.equal(path.dirname(root), fs.realpathSync(os.tmpdir()));
  assert.match(path.basename(root), /^opf-publish-[a-zA-Z0-9]+$/);
  fs.rmSync(root, {recursive: true});
});
process.chdir(root);
const git = (...args) => execFileSync('git', args, {encoding: 'utf8'}).trim();
git('init', '-q');
git('config', 'user.email', 'test@example.org');
git('config', 'user.name', 'Test');
const tree = git('write-tree');
const make = (name, ...parents) => git('commit-tree', tree, '-m', name, ...parents);
const a = make('A'), b = make('B', '-p', a), c = make('C', '-p', b), d = make('D', '-p', a);
git('tag', 'v1', b);

function files(prefix) {
  const dir = fs.mkdtempSync(path.join(root, 'artifacts-'));
  for (const suffix of ['arm64-v8a', 'armeabi-v7a', 'x86_64']) {
    fs.writeFileSync(`${dir}/${prefix}-${suffix}.apk`, 'apk');
  }
  return dir;
}

function remote() {
  const state = {tag: null, release: null, assets: [], stable: []};
  const repos = {
    listReleases: () => [{draft: true, tag_name: 'dev-latest', id: 99}, ...state.stable,
      ...(state.release ? [state.release] : [])],
    listReleaseAssets: () => [...state.assets],
    createRelease: params => ({data: state.release = {...params, id: 1}}),
    getRelease: () => ({data: state.release}),
    updateRelease: params => Object.assign(state.release, params),
    deleteRelease({release_id}) {
      assert.equal(release_id, 1);
      state.release = null;
      state.assets = [];
    },
    uploadReleaseAsset({name, data, release_id}) {
      assert.equal(release_id, 1);
      assert.ok(!state.assets.some(asset => asset.name === name));
      const asset = {name, id: name, state: 'uploaded', size: data.length};
      state.assets.push(asset);
      return {data: asset};
    },
    deleteReleaseAsset({asset_id}) {
      state.assets = state.assets.filter(asset => asset.id !== asset_id);
    },
  };
  const refs = {
    getRef() {
      if (!state.tag) throw Object.assign(new Error('missing tag'), {status: 404});
      return {data: {object: {sha: state.tag}}};
    },
    createRef({sha}) { state.tag = sha; },
    updateRef({sha}) { state.tag = sha; },
    deleteRef() { state.tag = null; },
  };
  const api = {rest: {repos, git: refs}, paginate: async list => list()};
  const run = (sha, prefix, dev = true) => publish(api,
    {sha, ref: dev ? 'refs/heads/master' : 'refs/tags/v1', repo: {}}, prefix, files(prefix));
  return {state, repos, refs, run};
}

const prefixA = 'OpenPhotoFrame-1.12.1-dev-0114';
const prefixB = 'OpenPhotoFrame-1.12.1-dev-0115';
const prefixC = 'OpenPhotoFrame-1.12.1-dev-0116';

function expectBuild(state, sha, prefix) {
  assert.equal(state.tag, sha);
  assert.equal(state.release.draft, false);
  assert.ok(state.release.body.includes(`Commit: ${sha}`));
  assert.deepEqual(state.release.body.match(/^Version:.*$/gm), [`Version: ${prefix.slice('OpenPhotoFrame-'.length)}`]);
  assert.deepEqual(state.assets.map(asset => asset.name).sort(),
    ['arm64-v8a', 'armeabi-v7a', 'x86_64'].map(abi => `${prefix}-${abi}.apk`));
}

test('B can publish despite C existing; a late B never replaces published C', async () => {
  const {state, run} = remote();
  await run(b, prefixB);
  expectBuild(state, b, prefixB);
  await run(c, prefixC);
  await run(b, prefixB);
  expectBuild(state, c, prefixC);
  assert.throws(() => plan(d, true, c, []), /Divergent/);
});

test('a stale tag does not permit rollback; retry repairs tag and old leftovers', async () => {
  const {state, run} = remote();
  await run(c, prefixC);
  state.tag = a;
  state.assets.push({id: 55, name: `${prefixC}-debug.apk`});
  await run(b, prefixB);
  assert.equal(state.tag, a);
  await run(c, prefixC);
  expectBuild(state, c, prefixC);
});

test('published stable retires older dev and prevents resurrection, but keeps newer dev', async () => {
  const {state, run} = remote();
  await run(a, prefixA);
  state.stable.push({tag_name: 'v1', draft: false, prerelease: false});
  await run(b, 'stable', false);
  await run(a, prefixA);
  await run(b, prefixB);
  assert.equal(state.release, null);
  assert.equal(state.tag, null);
  await run(c, prefixC);
  await run(b, 'stable', false);
  expectBuild(state, c, prefixC);
});

test('retry stable cleanup after interrupted tag deletion without removing a newer tag', async () => {
  const {state, refs, run} = remote();
  await run(a, prefixA);
  const remove = refs.deleteRef;
  refs.deleteRef = () => { throw new Error('interrupted'); };
  await assert.rejects(run(b, 'stable', false), /interrupted/);
  assert.equal(state.release, null);
  assert.equal(state.tag, a);
  refs.deleteRef = remove;
  await run(b, 'stable', false);
  assert.equal(state.tag, null);
  state.tag = c;
  await run(b, 'stable', false);
  assert.equal(state.tag, c);
});

test('a manually published non-v stable tag also prevents resurrection', async () => {
  const {state, run} = remote();
  git('tag', 'manual', b);
  state.stable.push({tag_name: 'manual', draft: false, prerelease: false});
  await run(a, prefixA);
  assert.equal(state.release, null);
});

test('failure during upload or metadata update preserves the last good release', async () => {
  for (const method of ['uploadReleaseAsset', 'updateRelease']) {
    const {state, repos, run} = remote();
    await run(b, prefixB);
    const previous = repos[method];
    repos[method] = params => {
      if (params.name?.endsWith('arm64-v8a.apk')) return previous(params);
      throw new Error('network error');
    };
    await assert.rejects(run(c, prefixC), /network error/);
    expectBuild(state, b, prefixB);
    repos[method] = previous;
    await run(c, prefixC);
    expectBuild(state, c, prefixC);
  }
});

test('publish and repair the version line only after every APK is staged', async () => {
  const {state, repos, run} = remote();
  const update = repos.updateRelease;
  repos.updateRelease = params => {
    assert.equal(state.assets.length, 3);
    assert.match(params.body, /^Version: 1\.12\.1-dev-0115$/m);
    update(params);
  };
  await run(b, prefixB);
  const original = state.release.body;
  for (const replacement of ['', 'Version: stale\n']) {
    state.release.body = original.replace(/^Version: .*\n/m, replacement);
    state.assets.pop();
    await run(b, prefixB);
    assert.equal(state.release.body, original);
    expectBuild(state, b, prefixB);
  }
});

test('lost metadata reply does not roll back an already published version', async () => {
  const {state, repos, run} = remote();
  await run(b, prefixB);
  const update = repos.updateRelease;
  repos.updateRelease = params => {
    update(params);
    throw new Error('lost reply');
  };
  await run(c, prefixC);
  expectBuild(state, c, prefixC);
});

test('reject missing, empty and extra APKs including debug before publication', () => {
  const dir = fs.mkdtempSync(path.join(root, 'artifacts-'));
  fs.writeFileSync(`${dir}/app-arm64-v8a.apk`, 'apk');
  fs.writeFileSync(`${dir}/app-armeabi-v7a.apk`, 'apk');
  assert.throws(() => validate('app', dir), /Expected exactly/);
  fs.writeFileSync(`${dir}/app-x86_64.apk`, '');
  assert.throws(() => validate('app', dir), /Invalid APK/);
  fs.writeFileSync(`${dir}/app-x86_64.apk`, 'apk');
  fs.writeFileSync(`${dir}/app-debug.apk`, 'apk');
  assert.throws(() => validate('app', dir), /Expected exactly/);
});
