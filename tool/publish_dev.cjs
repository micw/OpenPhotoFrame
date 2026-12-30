'use strict';

const fs = require('node:fs');
const {execFileSync, spawnSync} = require('node:child_process');

const tag = 'dev-latest';
const ref = `tags/${tag}`;
const directory = 'release-apks';

function validate(prefix, dev, dir = directory) {
  const variants = ['arm64-v8a', 'armeabi-v7a', 'x86_64'];
  if (dev) variants.push('debug');
  const names = variants.map(variant => `${prefix}-${variant}.apk`);
  const files = fs.readdirSync(dir);
  if (files.length !== names.length || !names.every(name => files.includes(name))) {
    throw new Error(`Expected exactly: ${names.join(', ')}`);
  }
  for (const name of names) {
    const file = fs.lstatSync(`${dir}/${name}`);
    if (!file.isFile() || !file.size) throw new Error(`Invalid APK: ${name}`);
  }
  return names;
}

function commit(revision) {
  return execFileSync('git', ['rev-parse', '--verify', '--end-of-options', `${revision}^{commit}`],
    {encoding: 'utf8'}).trim();
}

function ancestor(older, newer) {
  const result = spawnSync('git', ['merge-base', '--is-ancestor', older, newer]);
  if (result.status === 0) return true;
  if (result.status === 1) return false;
  throw new Error(`Cannot compare ${older} and ${newer}`);
}

// The old workflow updated the description, but not the tag. Use the published
// commit line as the watermark, including during recovery from a partial update.
function publishedCommit(release) {
  const match = /^Commit: ([0-9a-f]{40})\s*$/m.exec(release.body || '');
  if (!match || !release.prerelease) throw new Error('Unrecognized dev-latest release');
  return commit(match[1]);
}

function plan(candidate, dev, current, stable) {
  if (!dev) return current && ancestor(current, candidate) ? 'retire' : 'skip';
  if (stable.some(sha => ancestor(candidate, sha))) return 'skip';
  if (!current) return 'publish';
  if (current === candidate) return 'repair';
  if (ancestor(candidate, current)) return 'skip';
  if (ancestor(current, candidate)) return 'publish';
  throw new Error('Divergent dev history; refusing to replace the published build');
}

async function existingTag(git, repo) {
  try {
    return (await git.getRef({...repo, ref})).data.object.sha;
  } catch (error) {
    if (error.status !== 404) throw error;
    return null;
  }
}

async function setTag(git, repo, from, to) {
  if (from === to) return;
  if (!to) await git.deleteRef({...repo, ref});
  else if (!from) await git.createRef({...repo, ref: `refs/${ref}`, sha: to});
  else await git.updateRef({...repo, ref, sha: to, force: true});
}

async function publish(github, context, prefix = process.env.PREFIX, dir = directory) {
  const repo = context.repo;
  const {repos, git} = github.rest;
  const dev = context.ref === 'refs/heads/master';
  const candidate = commit(context.sha);
  const names = validate(prefix, dev, dir);
  const releases = await github.paginate(repos.listReleases, {...repo, per_page: 100});
  const current = releases.find(r => !r.draft && r.tag_name === tag);
  const stable = releases.filter(r => !r.draft && !r.prerelease);
  const oldTag = await existingTag(git, repo);
  // Stable cleanup may have stopped between deleting the release and its tag.
  const previousCommit = current ? publishedCommit(current) : (!dev && oldTag && commit(oldTag));
  const action = plan(candidate, dev, previousCommit,
    dev ? stable.map(r => commit(`refs/tags/${r.tag_name}`)) : []);
  console.log(`${action} ${tag} for ${candidate}`);
  if (action === 'skip') return;

  if (action === 'retire') {
    if (current) await repos.deleteRelease({...repo, release_id: current.id});
    if (oldTag && ancestor(commit(oldTag), candidate)) await setTag(git, repo, oldTag, null);
    return;
  }

  const version = /^OpenPhotoFrame-(\d+\.\d+\.\d+-dev-\d{4,})$/.exec(prefix)?.[1];
  if (!version) throw new Error(`Invalid development APK prefix: ${prefix}`);
  const versionLine = `Version: ${version}`;
  const release = current || (await repos.createRelease({...repo, tag_name: tag,
    target_commitish: candidate, name: 'Development Build (Latest)', draft: true, prerelease: true})).data;
  const target = {...repo, release_id: release.id};
  const assets = await github.paginate(repos.listReleaseAssets, {...target, per_page: 100});
  const remove = asset => repos.deleteReleaseAsset({...repo, asset_id: asset.id});
  const staged = new Set();
  try {
    // Distinct descendant builds have distinct commit counts. Keep the last
    // good set available until every new file has finished uploading.
    for (const name of names) {
      const previous = assets.find(asset => asset.name === name);
      if (previous && action === 'repair' && previous.state === 'uploaded' && previous.size > 0) continue;
      if (previous) await remove(previous); // stale upload from an interrupted run
      const data = fs.readFileSync(`${dir}/${name}`);
      staged.add(name);
      const asset = (await repos.uploadReleaseAsset({...target, name, data})).data;
      if (asset.state !== 'uploaded' || asset.size !== data.length) throw new Error(`Incomplete ${name}`);
    }
    await setTag(git, repo, oldTag, candidate);
    if (action === 'publish') {
      await repos.updateRelease({...target, draft: false, prerelease: true,
        body: `Latest development build from master branch.\n\n${versionLine}\nCommit: ${candidate}\nBuilt: ${new Date().toISOString()}\n\n⚠️ This is an unstable development build. Use at your own risk.`});
    } else {
      // Repair legacy metadata without changing the original build timestamp.
      const body = current.body.replace(/^Version:.*(?:\r?\n|$)/gm, '')
        .replace(/^Commit: /m, `${versionLine}\nCommit: `);
      if (body !== current.body) await repos.updateRelease({...target, body});
    }
  } catch (error) {
    // A timeout may be a lost reply. Never roll back an already published set.
    const actual = (await repos.getRelease(target)).data;
    if (actual.draft || publishedCommit(actual) !== candidate) {
      await setTag(git, repo, await existingTag(git, repo), oldTag);
      if (!current) await repos.deleteRelease(target);
      else {
        const pending = await github.paginate(repos.listReleaseAssets, {...target, per_page: 100});
        for (const asset of pending) if (staged.has(asset.name)) await remove(asset);
      }
      throw error;
    }
    if (action === 'repair') throw error;
  }
  for (const asset of assets) {
    if (!names.includes(asset.name)) await remove(asset);
  }
}

if (require.main === module) validate(process.env.PREFIX, process.env.GITHUB_REF === 'refs/heads/master');
module.exports = {publish, validate, plan};
