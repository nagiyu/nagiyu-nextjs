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

# exports の 3 つの入口を、require と import の両方で読む。
# CJS 版は dist/cjs の {"type": "commonjs"} が無いと ESM として読まれて壊れるので、require で見る。
# ESM 版は、next の中を拡張子なしで import すると素の Node が解決できない (next は exports を持たない) ので、import で見る
cat > check.cjs <<'CJS'
const nextjs = require('@nagiyu/nextjs');
const middleware = require('@nagiyu/nextjs/middleware');
const session = require('@nagiyu/nextjs/session');
if (typeof nextjs.createHealthRoute !== 'function') throw new Error('require: @nagiyu/nextjs が読めない');
if (typeof middleware.createAuthMiddleware !== 'function') throw new Error('require: @nagiyu/nextjs/middleware が読めない');
if (typeof session.createSessionGetter !== 'function') throw new Error('require: @nagiyu/nextjs/session が読めない');
CJS
cat > check.mjs <<'MJS'
import * as nextjs from '@nagiyu/nextjs';
import * as middleware from '@nagiyu/nextjs/middleware';
import * as session from '@nagiyu/nextjs/session';
if (typeof nextjs.createHealthRoute !== 'function') throw new Error('import: @nagiyu/nextjs が読めない');
if (typeof middleware.createAuthMiddleware !== 'function') throw new Error('import: @nagiyu/nextjs/middleware が読めない');
if (typeof session.createSessionGetter !== 'function') throw new Error('import: @nagiyu/nextjs/session が読めない');
MJS
node check.cjs
node check.mjs

# 配った型で検査されていることを、間違った型の引数が型エラーになることで見る。型が any に落ちると、ここで気づける。
# skipLibCheck を付けるのは、依存の next-auth (@auth/core) の型の中に nodenext で解決できない import があり、こちらでは直せないため。
# 付けても、このパッケージの型が解決できなければ any に落ち、下の @ts-expect-error で気づける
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
npx --no-install tsc --noEmit --strict --skipLibCheck --module nodenext --moduleResolution nodenext --types node types-check.ts

echo "ok: @nagiyu/nextjs"
