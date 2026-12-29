# worktree のテストを拾わない設定

エージェントの worktree は `.claude/worktrees/` にでき、Vitest と Jest は既定でその中のテストも拾う。外しているかを、テストを 1 件置いて判定する。
**設定ファイルは書き換えない。**

## 判定する

ルートの `package.json` の依存と `scripts` に Vitest も Jest も無ければ `対象が無い`。あれば、ランナーごとにルートで行う。

1. 一覧を出す。Vitest は `vitest list --filesOnly`、Jest は `jest --listTests`。`scripts` が `-c` / `--config` を渡していれば同じものを付け、
   違う設定が複数あれば設定ごとに行う
2. 一覧から `.claude/worktrees/` の外のテストを 1 つ(`projects` があれば project ごとに 1 つ)選び、ルートからそのテストまでのフォルダにあるランナーの設定ファイルと一緒に、
   同じ相対パスで `.claude/worktrees/<まだ無い名前>/` の下へ写す
3. 1 と同じコマンドをもう一度走らせる
4. 2 で作ったフォルダだけを消す(`.claude/worktrees/` も 2 で作ったなら、それも)。前からある worktree には触らない

上から順に当てて 1 つにする。

- `足りない`: 次のどれか
  - 1 で `.claude/worktrees/` の下のテストが出たか、そこのファイルを理由に失敗した(2 以降は要らない)
  - 3 で写したテストが出たか、3 だけが失敗した
  - Jest で、`testPathIgnorePatterns` だけで外している
- `外している`: 3 で元のテストが出て、写したテストが出なかった
- `確かめられない`: どれでもない

## 渡す

ランナーごとに 1 行、`<ランナー>: <判定> — <足す行と、そのファイル>` の形で渡す。`確かめられない` には理由を添える。
足す行は [TypeScript の規約](../../library/typescript/rules/typescript.md)の「テストランナーの対象」の形にし、今の設定にある値は残す。
`projects` があれば、ルートではなく、写したテストを拾った project の設定に足す(ルートの値は引き継がれないことがある)。
Vitest の `projects` の glob が `.claude/worktrees/` の設定ファイルに当たるなら、`projects` にも `"!**/.claude/worktrees/**"` を足す。

足した後は「判定する」をもう一度行い、元のテストが出て写したテストが出なければよい、と添える。
