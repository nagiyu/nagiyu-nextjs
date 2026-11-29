#!/usr/bin/env bash
# pack した tarball を別のディレクトリに入れ、使う側と同じ形で読めるかを確かめる。
# files や exports、ビルドの書き損じは、リポジトリの中のファイルを直接見ても気づけず、publish してから表に出るため、tarball で見る
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT

# npm pack は prepack でビルドするので、publish と同じ中身になる
tarball=$(cd "$repo_dir" && npm pack --silent --pack-destination "$work_dir" | tail -n 1)
# 使う側には、peer dependency の next を、開発で使っているのと同じ版で入れる
next_version=$(cd "$repo_dir" && node -p "require('./node_modules/next/package.json').version")

consumer="$work_dir/consumer"
mkdir -p "$consumer"
cd "$consumer"
# package.json に type を書かず、既定の CommonJS の使う側にする。ESM の確認は .mjs で行う
npm init -y >/dev/null
npm install --silent --no-save --no-package-lock "$work_dir/$tarball" "next@$next_version" typescript@6 @types/node@26

# exports の 3 つの入口を読む。
# CJS 版は dist/cjs の {"type": "commonjs"} が無いと ESM として読まれて壊れるので、require で中身まで読む
cat > check.cjs <<'CJS'
const nextjs = require('@nagiyu/nextjs');
const middleware = require('@nagiyu/nextjs/middleware');
const session = require('@nagiyu/nextjs/session');
if (typeof nextjs.createHealthRoute !== 'function') throw new Error('require: @nagiyu/nextjs が読めない');
if (typeof middleware.createAuthMiddleware !== 'function') throw new Error('require: @nagiyu/nextjs/middleware が読めない');
if (typeof session.createSessionGetter !== 'function') throw new Error('require: @nagiyu/nextjs/session が読めない');
CJS
# ESM 版は next/server を拡張子なしで import しており、exports を持たない next の中を素の Node は解決できない。
# Next.js のバンドラーを通せば読めるので、ここでは import の条件で入口が dist/src のファイルに解決され、そのファイルがあることまでを見る
cat > check.mjs <<'MJS'
import { existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
for (const specifier of ['@nagiyu/nextjs', '@nagiyu/nextjs/middleware', '@nagiyu/nextjs/session']) {
  const file = fileURLToPath(import.meta.resolve(specifier));
  if (!file.includes('/dist/src/') || !existsSync(file)) throw new Error(`import: ${specifier} が dist/src に解決されない (${file})`);
}
MJS
node check.cjs
node check.mjs

# 配った型で検査されていることを、間違った型の引数が型エラーになることで見る。型が any に落ちると、ここで気づける。
# 解決の仕方は、使う側の Next.js のアプリの既定の tsconfig (moduleResolution が bundler、skipLibCheck が true) に合わせる。
# nodenext では、実行時と同じく next/server を解決できないため
# ./types/next-auth は型だけの入口なので、読み込んだときに next-auth の Session の user が SessionUser になることで見る
cat > types-check.ts <<'TYPES'
import '@nagiyu/nextjs/types/next-auth';
import type { Session } from 'next-auth';
import { parseTestUserRoles } from '@nagiyu/nextjs';
import { createAuthMiddleware } from '@nagiyu/nextjs/middleware';
import { createTestSessionExpires } from '@nagiyu/nextjs/session';

parseTestUserRoles('admin,user');
// @ts-expect-error 文字列でない引数は型エラーになる
parseTestUserRoles(1);
void createAuthMiddleware;
void createTestSessionExpires;

declare const session: Session;
const roles: string[] = session.user.roles;
// @ts-expect-error SessionUser に無い項目は型エラーになる
void session.user.notExists;
void roles;
TYPES
npx --no-install tsc --noEmit --strict --skipLibCheck --module esnext --moduleResolution bundler --types node types-check.ts

echo "ok: @nagiyu/nextjs"
