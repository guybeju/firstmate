# 在新機器上裝這個 fork：firstmate 加議題看板

這一頁從零開始，把這個 fork 的 firstmate 與議題看板裝到一台新機器上，每一步都附上怎麼確認做對了。
讀者可以是人，也可以是 agent。
內容只取自這個 fork `carry` 分支上追蹤的檔案；已經有別的文件寫好的地方，這裡只連過去，不重抄。

這一頁在 `carry` 分支上。
fork 的首頁顯示的是 `main`，和上游一樣，但首頁右側 About 的網站連結指到這一頁；要給別人看時，用同一個指到 `carry` 的網址：<https://github.com/guybeju/firstmate/blob/carry/FORK-SETUP.markdown>。

## 0. 先知道的事

- **為什麼用 fork 而不是上游**：看板（`myshape/` 與 `bin/myshape*.sh`）和 first mate 這一側接看板的指令（`bin/fm-board*.sh`、`bin/fm-dispatch-plan.sh`、`fm-board/`）在 <https://github.com/guybeju/myshape> 開發。
  fork 的 `carry` 分支帶著兩者的一份釘住的副本，路徑和這裡寫的一樣，來自 [`myshape.lock`](myshape.lock) 記的那個 commit。
  `carry` 是上游的 `main` 加上這份副本，再加上 fork 自己的修正，包括上游的指令裡接看板的六個地方（`bin/fm-session-start.sh` 一處、`bin/fm-captain-hold.sh` 四處、`bin/fm-fleet-snapshot.sh` 一處）；上游沒有這些東西。
  `bin/fm-fleet-snapshot.sh` 那一處是封存 blocker 的修正：code root 沒有它時，看板不回報那個 home（第 5 步的「不對時」）。
  `carry` 以外的 fork（例如另一台機器自己的 fork）要先把這個修正移植過去、提交、更新那個 home，看板才會回報；vendor 不會帶來。
  怎麼移植這個修正與其他 hook 點、怎麼做第一次 vendor，照 [port kit](fm-board/spec/port-to-a-fork.markdown)（第 2 節 hook 點的 PR、第 3 節第一次 vendor）；要移植的檔與那幾行也寫在[這一側的 handover](fm-board/spec/handover.markdown) 第 2 節。
  fork 的 `main` 和上游的 `main` 相同，所以只 clone 不切換時，手上是沒有看板的上游版本。
- **怎麼跟著 `carry`**：home 的 checkout 停在預設分支 `main`，由 `config/self-update-source` 讓更新改從 fork 的 `carry` 前進。
  這個檔的規則在 [configuration「Self-update source」](docs/configuration.md#self-update-source-configself-update-source)。
  不要 `git clone -b carry`，也不要 `git checkout carry`：停在非預設分支的 checkout 會被更新跳過，開 session 時也會報 `TANGLE`（[configuration「Toolchain」](docs/configuration.md#toolchain) 的 Checkout diagnostics）。
- **兩種樣子**：只有一台機器、只有主 home，是第 1 到 7 步。
  有 second mate（同機或遠端）時，順序與多出來的步驟在第 8 節，先讀完再動手。
- **下面的路徑**：`<clone>` 是 fork clone 下來的目錄，同時也是主 home。
  沒有特別說的指令，工作目錄都是 `<clone>`。
- **給 agent 的提醒**：不是要當 first mate 的 session，不要把 `<clone>` 當專案目錄打開。
  上游的 `CLAUDE.md` 會匯入 `AGENTS.md`，`.claude/settings.json` 又掛了 hook，打開的 session 會自認是 first mate（[看板 spec「在哪裡、怎麼實作」](myshape/spec/README.markdown)）。
  從別的目錄開，用絕對路徑或 `git -C <clone>` 下指令。

## 平台：驗過什麼、沒驗過什麼

先看這一節，決定這台機器要不要多做驗證。

- **Linux**：上游的 README 列為支援的平台。
  看板在 Linux 上開發；看板自己的測試現在在 guybeju/myshape 的 CI 上跑，不在 `carry` 上（怎麼跑在 [handover](myshape/spec/handover.markdown) 第 1 節），handover 第 3 節沒有另外記一筆 Linux 全套測試的結果。
- **macOS**：上游的 README 列為支援的平台。
  看板的全套測試在 macOS 上跑過，記在 handover 第 3 節：當時的 commit 是 `faa7a8f6`，不設 `TMPDIR`。
  `PATH` 預設（bash 5.3.20）與 `PATH="/bin:$PATH"`（每一層都是 bash 3.2.57）結果相同：第一段 23 項、第二段 13、第三段 14、第四段 14、第五段 8 加上 `skip: firefox not found`、第六段 9，沒有失敗。
  工具是 BSD 的 `cut`、`awk`、`sed`、`grep`，`jq`，node 26.13.1，curl 8.7.1。
  用真的瀏覽器走頁面的那個測試因為沒有 Firefox 而跳過，handover 也註明最後的 commit 要再跑一次。
  那台 Mac 是遠端的 second mate，不是跑看板服務的主 home。
- **Windows、WSL**：沒有驗過。
  上游的 README 只列 macOS 與 Linux，這個 fork 也沒有 firstmate 加看板在 Windows 或 WSL 上跑過的紀錄。
  原生 Windows（Git Bash）上看板自己跑得起來，但它在那裡只執行 `.exe`、`.js`、`.mjs` 與 `.cjs`，拒絕啟動 first mate 這一側的 bash 腳本 `bin/fm-board.sh`（[contracts](myshape/spec/contracts.markdown) 第 7 節「Windows」），所以在 Windows 的機器上要用 WSL。

從零裝起這件事本身沒有完整驗過：handover 第 3 節的結果都來自已經在用的 home。
這一頁的第 2、3、5、6 步曾在 Linux 上一個暫時的 home 裡照本頁走過一遍，用 curl 代替瀏覽器開看板；第 4 步（開 session、補齊工具到能派工）與第 8 節沒有從零走過。
那一次走在 `carry` 改成帶釘住的副本之前，所以第 3 步後來加上的 `bin/fm-board-vendor.sh --check` 確認沒有從零走過。

macOS 上 `bin/myshape*.sh` 與 `bin/fm-board.sh` 用的是 `PATH` 上第一個 `bash`（腳本第一行是 `#!/usr/bin/env bash`），細節在 handover 第 1 節。
遠端的 second mate 會跑 `bin/fm-dispatch-plan.sh` 的 `order`、`queues-in` 與 `machine`（主 home 的 `machines` 經 `bin/fm-on.sh` 叫它，第 8 節第 7 點），以及 `bin/fm-board.sh tag` 對佇列副本的檢查（第 8 節第 6 點）；它們照 bash 3.2 與 BSD 工具寫。
主 home 讀「機器」分頁時也經 `bin/fm-on.sh` 在遠端跑 `bin/fm-fleet-capacity.sh --json`，那邊沒有這支指令時改讀 `bin/fm-capacity.sh --json`；`bin/fm-fleet-capacity.sh` 還沒有在真的 Mac 上跑過。
`machine` 還沒有在真的 Mac 上跑過（[dispatch-plan 的說明](dispatch-plan/spec/dispatch-plan.markdown)第 11 節「沒有測到的」）；Mac 上沒有 `timeout` 時它自己的時間上限不生效，整次呼叫仍由主 home 那邊的 20 秒切掉。
在 GitHub 的 macOS 機器上用 `/bin/bash` 3.2 跑過一次（guybeju/myshape 的 <https://github.com/guybeju/myshape/actions/runs/45400618489/attempts/2>）：`fm-board/test/stage-1-tag.sh` 的 18 項全過，`dispatch-plan/test` 有一項 `order` 的測試失敗（`every item the captain says is done waits for a check, and nothing else`）；那次 macOS 上的失敗不修。

## 1. 需要的東西

firstmate 本身的需求只在上游的文件寫一次，照那裡準備：

- [README「Requirements」](README.md#requirements)：一個支援的主 harness、`git`、`gh`（`gh auth login` 登入）、執行期 backend 的工具（預設 tmux）。
- [configuration「Toolchain」](docs/configuration.md#toolchain)：每個 home 都要的工具清單（`node`、`git`、`gh`、`no-mistakes`、`gh-axi`、`chrome-devtools-axi`、`tasks-axi`、`quota-axi`），加上依 backend 多出來的工具（tmux 要 `tmux` 與 `treehouse`）。
  第一次開 session 時 first mate 會列出缺的與太舊的工具，經你同意才裝，所以不必事先裝齊。

看板多要的東西（[rollout「前提」](fm-board/spec/rollout.markdown)）：

- 主 home：`node` 22 以上與 `jq`。
  看板只跑編譯好的 `dist/`，不需要 TypeScript 支援。
- 開看板的瀏覽器預設要在主 home 這台機器上：服務只綁 `127.0.0.1`（[contracts](myshape/spec/contracts.markdown) 第 6.2 節）。
  要從手機打開，照 contracts 第 6.2 節「遠端名稱」：在主 home 寫 `config/myshape-remote.json`（這台電腦的 `<電腦>.<tailnet>.ts.net` 名稱與 Tailscale 登入），跑 `bin/myshape.sh restart`，再用 `tailscale serve` 的 HTTP 轉送（`tailscale serve --bg <埠>`）把那個名稱轉到看板的埠；不要用它的 TCP 轉送（`--tcp`、`--tls-terminated-tcp`），那樣看板分不出請求是誰送的（[看板的 handover](myshape/spec/handover.markdown) 第 4 節）。
  沒有這個檔、或檔是空的時只認本機，和以前一樣；檔讀不懂時也只認本機，`state/myshape/service.log` 寫原因。
  手機的網址是把 `bin/myshape.sh open` 印的 `http://127.0.0.1:<埠>` 換成 `https://<名稱>`，`#t=` 之後不變。
  有兩件事只在這台 PC 上能做（contracts 第 6.2 節）：
  讓看板執行程式的確認：手機上不顯示「確認…」，改寫「只能在 PC 上確認」。
  打開排程某一場結果連結的報告（主 home `data/` 子目錄裡的 `.md` 檔）：手機上只有它的名稱（`data/…`）加「（請在 PC 上打開）」。
- 遠端 second mate 的機器：只要 `jq`，不需要 `node`（第 8 節）。
- `quota-axi` 對看板是選用的：主 home 沒有它時，「用量」面板寫「這台機器沒有 quota-axi，看不到 Claude 的用量。」，其他照常（[adapter](fm-board/spec/adapter.markdown) 第 3.1 節）。
  看板只顯示這台機器預設的那一個 Claude 帳號：在 shell 設的 `QUOTA_AXI_CLAUDE_PROFILES` 傳不到看板的 feed，遠端 second mate 那台的帳號也不顯示（[狀態數字](myshape/spec/status-metrics.markdown)「已知的限制」）。
- 「機器」分頁的讀數來自 `bin/fm-fleet-capacity.sh`，跟著釘住的副本進來，不用另外裝（[adapter](fm-board/spec/adapter.markdown) 第 3.1 節）；它不需要 `flock` 或 `setsid`。
  選用的、不進 git 的 `config/fleet-capacity-routes` 加上沒有 second mate 的機器，格式寫在那支指令的檔頭；這些機器要用金鑰檔或 ssh config 就能登入，因為看板給程式的環境沒有 `SSH_AUTH_SOCK`，`BatchMode` 也從不詢問。
  卡上的手機清單來自每台機器自己的 `~/.local/state/fm-host-facts/host-facts.json`，由 Firstmate 以外的程式寫；沒有這個檔的機器就沒有手機清單。
  這個 fork 的 `bin/fm-capacity.sh --json` 給 `threads`（這個系統看到的執行緒數）與磁碟的 `total_gb`，所以卡上有 CPU 長條與執行緒數，磁碟一行有總量與長條；讀不到負載或執行緒數時沒有 CPU 長條，讀不到磁碟總量時那一行只有剩多少。
  它不給最上層的 `wsl` 與 `lanes.machine`，看板這一側改用 auto 模式才有的 `vitals.wsl` 與 `budget.machine_lanes`：不是 auto 模式時，在 WSL 裡的機器記憶體一行不標「只有 WSL 這一邊」，「共 N 件」只數列得出來的工作。
  Windows 的記憶體也只有 auto 模式才讀得到（`vitals.host`），卡上不顯示它。
- `pnpm` 只有在 guybeju/myshape 開發看板時才要；`firefox` 只有跑 first mate 這一側的頁面測試時才要（[這一側的 handover](fm-board/spec/handover.markdown) 第 1 節）。
  裝起來用兩個都不需要。
  主 home 的 `bin/fm-dispatch-plan.sh machines` 拿每台和共用工具清單 [`dispatch-plan/common-tools.tsv`](dispatch-plan/common-tools.tsv) 比（第 6 步）；清單上的 `shellcheck` 只有跑 `bin/fm-lint.sh` 時才要，它的版本照 `bin/fm-lint.sh --required-version`，這一節不另外寫。

**確認**：`node --version` 印出 22 以上，`jq --version` 有輸出；firstmate 自己的工具在第 4 步由啟動檢查確認。
**不對時**：照上面兩個上游連結安裝；`node` 低於 22 時看板的指令會停下並說要升級（第 5 步）。

## 2. clone fork

```
git clone https://github.com/guybeju/firstmate <clone>
```

fork 是公開的，用 https 讀取不需要憑證。
clone 下來的 `origin` 就是 fork；不需要另外加上游的 remote。
停在 clone 給的 `main`，不要切到別的分支。

**確認**：

```
git -C <clone> remote get-url origin        # https://github.com/guybeju/firstmate
git -C <clone> branch --show-current        # main
git -C <clone> merge-base --is-ancestor HEAD origin/carry && echo ok   # ok
```

最後一行印 `ok` 表示 `main` 可以快轉到 `carry`。
**不對時**：讀不到 fork 就查這台機器的對外連線或 proxy，不要改用需要憑證的網址（rollout R-3）。
`merge-base` 沒有印 `ok` 時，fork 的 `main` 有 `carry` 沒有的東西，快轉不會成功；這是 fork 維護者要處理的事，不要自己合併。

## 3. 跟到 `carry`

在 `<clone>` 寫 `config/self-update-source`，內容一行，第一個字是這台機器上指向 fork 的 remote 名稱：

```
mkdir -p <clone>/config
printf 'origin carry\n' > <clone>/config/self-update-source
```

然後更新。
還沒開過 session 時，直接在 shell 跑更新的指令（它是 `/updatefirstmate` 的第一步，[updatefirstmate 技能](.agents/skills/updatefirstmate/SKILL.md)；其餘步驟是重讀指示與重啟 second mate，這時還用不到）：

```
FM_HOME=<clone> <clone>/bin/fm-update.sh
```

已經在 session 裡時，改成對 first mate 下 `/updatefirstmate`；它印出 `reread-firstmate: yes` 時，重開 session 最乾淨。
環境裡的 `FM_HOME` 要嘛不設、要嘛指向 `<clone>`：指到別的 home，更新與後面的 `bin/fm-board.sh` 指令就會作用在那個 home 上（[configuration「FM_HOME」](docs/configuration.md#fm_home)）。
看板自己的指令 `bin/myshape.sh` 不讀 `FM_HOME`，它的 home 是 `MYSHAPE_HOME`，沒設就是 `<clone>`；`FM_HOME` 指到別的 home 而沒設 `MYSHAPE_HOME` 時，它回 2、什麼都不做，並說要改設 `MYSHAPE_HOME`（[contracts](myshape/spec/contracts.markdown) 第 9 節）。

**確認**：輸出的前兩行是

```
self-update source: origin carry (config/self-update-source)
firstmate: updated <舊 commit>..<新 commit> (instructions changed: …)
```

之後 `git -C <clone> rev-parse HEAD` 要等於 `git ls-remote https://github.com/guybeju/firstmate.git carry` 的第一欄，`<clone>/myshape/`、`<clone>/bin/myshape.sh`、`<clone>/bin/fm-board.sh` 與 [`<clone>/myshape.lock`](myshape.lock) 要存在。
再跑一次會印 `firstmate: already current`。
然後 `bin/fm-board-vendor.sh --check` 要印 `ok - <檔數> files match guybeju/myshape@<commit> (on main)`：看板與 first mate 這一側的副本和 `myshape.lock` 記的 commit 一模一樣。
它用 https 讀公開的 guybeju/myshape，不需要登入。

**不對時**：

- `config/self-update-source` 讀不懂、remote 不存在或分支名稱不合法時，整個更新在動任何東西之前停下並指出那個檔；照訊息改檔，不會退回 `origin`。
- `firstmate: skipped: …` 表示 checkout 髒了、不在預設分支或分歧了，更新什麼都沒動；照原因處理後再跑。
  原因是 `fetch of origin carry failed` 時是讀不到 fork，照第 2 步的「不對時」處理。
- `bin/fm-board-vendor.sh --check` 印 `not ok - <路徑>: …`：那個 vendor 進來的檔和釘住的 commit 不同（不同的內容、mode，少了，或多出來）。
  不要手改 vendor 進來的檔；要改的在 guybeju/myshape 改，經同步 PR 進來（第 7 節）。
  印的是 `not ok - fetch of main from https://github.com/guybeju/myshape failed` 時是讀不到 GitHub，照第 2 步的「不對時」處理。
- 不要為了讓更新過而刪掉 `config/self-update-source`：home 跟到 `carry` 之後，拿掉這個檔會被當成分歧，要手動處理（[configuration](docs/configuration.md#self-update-source-configself-update-source)、[rollout「已知限制」](fm-board/spec/rollout.markdown)）。

## 4. 開 session，補到能派工

照 [README「Install and launch」](README.md#install-and-launch) 在 `<clone>` 啟動主 harness，例如 Claude Code 是在 `<clone>` 裡跑 `claude`。
session 一開始會跑啟動檢查，列出缺的或太舊的工具與安裝指令；同意後 first mate 會裝能自動裝的，其餘照它印的說明手動裝（[configuration「Toolchain」](docs/configuration.md#toolchain)）。

**確認**：啟動摘要的 bootstrap 那一段沒有 `MISSING:`、`OUTDATED:`、`MISSING_MANUAL:`、`NEEDS_GH_AUTH`、`BACKEND_INVALID:` 這類行；全部正常時那一段是安靜的。
最後的證明是照 [README「Talk to it」](README.md#talk-to-it) 請它做一件專案裡的小事，看它派出 worker。

**不對時**：每一種診斷行的處理由 first mate 的 `bootstrap-diagnostics` 技能負責；照它印的指令或說明做。
這一步和看板無關，完全照上游的流程。

## 5. 開帳本，打開看板

開帳本，並讓看板接上 first mate（看板讀的是 firstmate 的 fleet ledger，[fleet-ledger](docs/fleet-ledger.md)；這是 first mate 這一側的指令 `bin/fm-board.sh`，不是看板的）：

```
bin/fm-board.sh setup
```

它開帳本，再寫看板的設定檔 `config/myshape-aggregator.json`：看板經它知道另一邊是 first mate，執行的兩支程式都是 `bin/fm-board.sh`（[contracts](myshape/spec/contracts.markdown) 第 7 節）。
已經有這個檔時不改它。

**確認**：印出 `ok setup 帳本已開` 與 `ok bind 看板的 aggregator 設定已寫：firstmate`，再跑一次印 `ok setup 帳本本來就開著` 與 `ok bind aggregator 設定本來就是 firstmate`；`config/fleet-ledger` 存在，`config/myshape-aggregator.json` 的內容是 `{"v":1,"name":"firstmate","feed":"bin/fm-board.sh","deliver":"bin/fm-board.sh"}`。

打開看板。
預設的埠是 47819；要換就在 `config/myshape-port` 寫一行 1024 到 65535 的埠號。

```
bin/myshape.sh open
```

它在需要時啟動看板服務，印出 `http://127.0.0.1:<埠>/#t=<token>`。
這個 home 第一次 `open` 之前，看板其他的指令（`create`、`list`、`status` 等）都會回 1，說這裡沒有看板、要先跑 `open`：服務第一次啟動時寫下的 `state/myshape/token` 是看板認這個 home 的依據。
在這台機器的瀏覽器打開那個網址，停留一分鐘以上。
服務在最近 2 分鐘內有人要過看板狀態時照各個 home 的間隔輪詢（[stage-3-data](myshape/spec/stage-3-data.markdown)「輪詢」），頁面在前景時每 5 秒要一次（contracts 第 10 節）。
沒有人看時改成慢慢讀：每個 home 上一次讀完後 900 秒、遠端的 3600 秒，讓卡的期限照常判斷。
首頁的頁首有一行「用量」，每一個分頁都看得到（窄的畫面上在底部分頁的正上方），按一下打開「用量」面板：這台機器 Claude 帳號的用量與重置時間（[狀態數字](myshape/spec/status-metrics.markdown)）。
首頁的「機器」分頁每台機器一張卡：資源與 first mate 放在那台上的 task（[machines](myshape/spec/machines.markdown)）。
卡上的工作照狀態分組：在跑、等你、卡住、等背景或外部、閒著、做完還沒收、狀態不明；沒有工作的組不出現，「閒著」與「做完還沒收」先收起來，按一下打開。
遠端的 second mate 要等那台也更新到這一版，分頁才看得出它的 agent 現在是不是正在做；在那之前，停著又沒說在等什麼的是「狀態不明」。
讀數由主 home 的 `bin/fm-board.sh` 在背景讀 `bin/fm-fleet-capacity.sh`，頁面開著時大約每分鐘一次，存在 `state/fm-board/machines.json`；還沒有讀數時分頁寫「還沒讀過各機器的資源；第一次讀取已經開始，稍後就會出現。」。
一台讀不到時卡上寫「問不到」與原因，留著上一次的數字，分頁鈕帶一個點；剛打開頁面、舊的讀數還沒換新時寫「更新中」。
這個分頁只給人看；決定派到哪台的仍是 `bin/fm-dispatch-plan.sh machines`（第 6 步），兩者各自讀每台機器。
然後：

```
bin/myshape.sh status
```

**確認**：有 `看板服務：在跑`、`程式目錄：<clone>`、`輪詢：進行中`、`aggregator：已接上（first mate）`、`aggregator 設定：firstmate，feed bin/fm-board.sh，deliver bin/fm-board.sh`，每一行 `home <id>：` 都是 `相同`（只有主 home 時只有 `home main：相同`）。
看板經 `bin/fm-board.sh` 讀 first mate 的資料、把頁面上的動作交給 first mate（[adapter](fm-board/spec/adapter.markdown) 第 3 節）。
那支程式在 git 裡追蹤、和 HEAD 相同，所以看板不用在頁面上確認就執行它。
它是 guybeju/myshape 在 `myshape.lock` 那個 commit 的副本，`bin/fm-board-vendor.sh --check` 確認這一點（第 3 步）。
沒有設定檔時這一行是 `aggregator：沒有接上（沒有 config/myshape-aggregator.json）`：頁面上的動作照常完成，要送出的會等看板接上之後依序送出（排程的通知過了期限的不送，頁面的寫入歷史記成「過期沒送」）；跑 `bin/fm-board.sh bind` 寫好設定檔，再跑一次 `bin/myshape.sh open`（下一次開 session 或下一個 `bin/fm-board.sh tag`、`split` 也會自己寫好，並印一行「看板的 aggregator 設定原本不在，已寫好：firstmate…」）。
`aggregator：沒有接上（config/myshape-aggregator.json 不能用：是空的，看板不執行任何程式）`：有人在那裡放了空檔，要看板不跑任何程式；要接回去就刪掉它再跑 `bin/fm-board.sh bind` 與 `bin/myshape.sh open`。
剛打開時 `home main：` 那一行可能是 `還沒讀到`，等一下再看。
除了頁面上的動作，看板也照自己的排程時鐘送排程的通知（`schedule.upcoming`、`schedule.due`、`schedule.missed`，一場到時間被結束時的 `schedule.untaken` 或 `schedule.timed_out`，排程過了結束日期時的 `schedule.ended`），不用人按：服務在跑時每 30 秒檢查一次，服務啟動時也檢查一次（[contracts](myshape/spec/contracts.markdown) 第 3.9 節）。
所以服務停過之後再啟動時，還在時段裡的場次照常開、通知寫明晚了多久，時段整個過去了的照排程設定的 `missed` 處理，預設是每個排程送一則 `schedule.missed`。
排程有備註（`bin/myshape.sh schedule note`）時，`schedule.upcoming`、`schedule.due` 與 `schedule.missed` 在固定的句子後面帶著那份備註，前面標明它是 agent 寫的參考資料，不是使用者的指示（contracts 第 7.1 節）。
看板也替每張卡計時（[lifecycle](myshape/spec/lifecycle.markdown)）：一張卡過了提醒期限還沒有人接手，看板送 first mate 一則提醒（`stall.nudge`）；過了交給使用者的期限，看板把它放到使用者面前，成為「沒人處理的議題」或「沒人接」卡。
一張卡提醒過某個狀態、離開它不到 2 小時又回到同一個狀態時，算同一段卡住，看板不再送一次提醒（lifecycle 第 1 節）。
這兩種卡和 first mate 的提議關閉排在待決事項後面，全部同時顯示在「等你決定」，看板不藏也不排隊；要少看幾張，用卡的排列與 hashtag 篩選（lifecycle 第 4 節）。有議題的「沒人接」卡上的〔請 first mate 處理〕送 first mate 一則訊息。
每個期限都在首頁「更多」分頁的「期限設定」調；期限設定與每張卡開始計時的時間存在 `data/myshape/lifecycle.json`，服務重啟不歸零。
看板只把卡放到使用者面前，從不自己派工、回答或關閉待決事項、自動封存議題（lifecycle 的不變式 I）。
一個 task 的 PR 就緒或合併之後 15 分鐘，看板還沒有收到 first mate 為它寫的 `ready` 或 `landed` 摘要（PR 就緒、合併時寫給看板的一到三句說明）時，看板送 first mate 一則筆記（`summary.missing`），每個缺少的摘要只送一次，服務重啟之後也一樣（[contracts](myshape/spec/contracts.markdown) 第 7.1 節「缺摘要」）。
議題頁那一列同時寫成「PR 就緒（還沒有摘要）」或「已合併（還沒有摘要）」，摘要來了標記就拿掉。
看板第一次用這一版啟動時把開始找的那一刻寫進 `data/myshape/summary-gaps.json`，比那一刻早的 PR 就緒與合併不通知也不標。

服務第一次成功啟動之後，主 first mate 每次開 session 都會檢查它：沒在跑就啟動，並在啟動摘要 fleet state 那一段的最後印一行 `看板服務：在跑`、`看板服務：原本沒在跑，已啟動`、`看板服務：原本沒有回應，已重新啟動`、`看板服務：已接上 firstmate，換上新的看板` 或 `看板服務：無法啟動：<原因>`（[`bin/fm-topic-session-start.sh`](bin/fm-topic-session-start.sh)）。
少了 `config/myshape-aggregator.json` 時它先寫好（同 `bin/fm-board.sh bind`），在跑的看板就換掉，印的是 `看板服務：已接上 firstmate，換上新的看板`。
看板原本沒在跑或沒有回應時，這一行接在啟動的那一行後面；啟動失敗時它排在 `看板服務：無法啟動：<原因>` 前面，失敗是最後一行。
沒拿到 session 鎖的唯讀 session、second mate 的 home、服務從來沒成功啟動過的主 home，都不檢查也不印這一行。

**不對時**：

- 指令以 exit 69 結束，stderr 是一行「看板服務無法啟動：<原因>。<怎麼修>。這次的要求沒有寫入。」（[contracts](myshape/spec/contracts.markdown) 第 9 節）；照那一行修。
  沒有 `node` 或低於 22、`myshape/dist/` 不完整（回第 3 步更新）、`config/myshape-port` 不合法，都在這一行說明。
  開 session 時的 `看板服務：無法啟動：<原因>` 是同一個原因，照著修，下一次開 session 或任何一個看板指令會再試。
- 上一次啟動失敗的原因在 `state/myshape/startup-error`，服務的輸出在 `state/myshape/service.log`（contracts 第 3 節）。
- 某個 home 顯示 `無法回報`、頁面上那個 home 的橫幅寫「這個 home 的 first mate 缺少封存 blocker 的修正：…」：那個 code root 的 `bin/fm-fleet-snapshot.sh` 沒有 fork 的封存 blocker 修正，看板先不回報那個 home；只有主 home 時也會出現。
  `carry` 有這個修正，跟著 `carry` 的 home 不會這樣；照橫幅把修正移植到那個 code root 再更新（第 0 節；不跟 `carry` 的 fork 照第 0 節的 port kit）。
- 某個 home 顯示其他原因的 `無法回報`（橫幅說原因，例如 `還沒換到 fork`）、`版本不相容` 或 `版本不同`，或頁面說帳本未開，表示那個 home 不在同一版或沒開帳本；只有主 home 時不會出現，有 second mate 時見第 8 節。
- `aggregator：沒有接上（<路徑> 的群組也能寫（權限 0775）；需要確認的程式不能讓群組寫…）`：設定檔寫的程式不是 git 追蹤、和 HEAD 相同的 `bin/` 底下的檔，又是群組能寫的。first mate 的設定檔只會在兩種情況遇到：`bin/fm-board.sh` 在 checkout 裡被改過、還沒提交，這時把那個改動還原之後再跑一次 `bin/myshape.sh open`（不要提交：vendor 進來的檔改過再提交，`bin/fm-board-vendor.sh --check` 就會失敗；要改的在 guybeju/myshape 改，經同步 PR 進來）；或是啟動看板的環境裡有 `MYSHAPE_ROOT_OVERRIDE`（first mate 開 session 與 `split` 時把自己的 `FM_ROOT_OVERRIDE` 換成這個名字交過去），指向 `bin/myshape.sh` 所在的 checkout 以外的目錄（這時每支程式都要確認），這時拿掉那個變數再跑 `bin/myshape.sh restart`。不要對整個 checkout 改權限。
- 不用時 `bin/myshape.sh stop` 停掉服務；主 first mate 下一次開 session 時會再把它啟動。

## 6. 裝規則，重開 session

規則告訴 first mate 什麼時候該跑看板的指令。
它是最後一步：要等第 5 步的 `status` 每個 home 都是 `相同` 才裝（[rollout](fm-board/spec/rollout.markdown) 第 7 步）。

```
bin/fm-board.sh install-rules
```

它把兩段規則各寫成一個標記區塊，放進 `data/captain.md` 與 `data/captain-shared.md`，區塊外的內容不動，寫之前備份到 `state/fm-board/rules-backup/`。
規則是 first mate 的，所以安裝的指令與範本（`fm-board/rules/`）都在 first mate 這一側。
它們在 guybeju/myshape 的 `adapters/firstmate/fm-board/rules/` 寫，跟著釘住的副本進來。

**確認**：輸出有 `captain.md：新增（v22）` 與 `captain-shared.md：新增（v8）`（已經裝過的是 `已更新` 或 `已是最新`）。
之後 `bin/fm-board.sh rules` 印出 `規則：captain.md 和範本相同（v22）；captain-shared.md 和範本相同（v8）`。
裝完重開主 first mate 的 session：規則在下一次 session 開始或下一次壓縮之後才生效（`install-rules` 自己也會印這一句）。
重開的 session 的啟動摘要裡會有第 5 步說的那一行；服務一直開著時是 `看板服務：在跑`。

主 home 的規則從 v15 起叫主 first mate 跑完 `bin/fm-dispatch-plan.sh order` 之後再跑 `bin/fm-dispatch-plan.sh machines`，照它的「該轉告」「該通知」做，v16 起也照「放到別台」做（[dispatch-plan 的說明](dispatch-plan/spec/dispatch-plan.markdown)第 10 節）。
項目要特定的作業系統、機器、共用清單以外的工具、另一個 clone 或登入時，在項目內文寫 `needs:` 行，一行一個；沒寫的項目只需要共用工具清單與它自己 repo 的 clone（[dispatch-plan 的說明](dispatch-plan/spec/dispatch-plan.markdown)第 10.1 節）。
要 `machines` 算出每個專案還能派幾個，每台機器最上層的 home 在 `config/project-capacity` 寫那台每個專案同時能跑幾個 worker；檔的格式在 [configuration「Project capacity」](docs/configuration.md#project-capacity-configproject-capacity)。
這個檔是選用的：有排隊的項目卻沒寫上限的專案，`machines` 印 `<專案>：這台沒有設上限（config/project-capacity），下一個：…`，派工照常。
**確認**：在主 home 跑 `bin/fm-dispatch-plan.sh machines`，每台機器一個區塊，第一行是 `<機器名>（<home>、…）：可以加（rule-v1）。` 接著負載、記憶體與磁碟（忙的時候是 `先等`，讀不到時是 `不知道`，括號裡寫原因）；寫了上限的專案各一行 `<專案>：上限 <n>，佔用 <m>，還能派 <k>。`（沒有位子時是 `滿了。`）。
最後的「環境差異」是每台和共用工具清單（`dispatch-plan/common-tools.tsv`）比的差距，寫成要補的事；清單上的 `pnpm` 與 `firefox` 只有開發與跑頁面測試時才要（第 1 步），`shellcheck` 只有跑 `bin/fm-lint.sh` 時才要。
它們沒裝不影響看板，`order` 派工的順序也不變；但清單對每個項目都算，所以「放到別台」列出的項目在缺它們的那台，沒有被項目宣告的 `needs:` 排除時是 `補齊後可以`，差距寫成 `裝 <工具>`，要 captain 同意。

**不對時**：

- `標記不成對`：檔案裡的區塊標記被改壞了，那個檔沒有動；照訊息手動整理成一對標記，或兩個都刪掉再裝。
- `檔頭不合上游的要求`：`data/captain-shared.md` 的檔頭缺了上游要求的句子，那個檔沒有動；照訊息補上。
- 輸出最後的啟動記憶預算那一行說 `config/startup-memory-budget` 不存在：這個檔由 session 開始時的啟動檢查建立，第 4 步開過 session 就會有；規則本身照樣裝好了。

## 7. 之後怎麼更新

- **看板或 first mate 這一側有新版**：修改先在 guybeju/myshape 合併。
  之後一個同步 PR 把那個 commit 帶進 `carry`：在 worker 自己的 checkout、名稱含 `board-sync` 的分支上跑 `bin/fm-board-vendor.sh vendor <commit>`，它也改 `myshape.lock`；不在 home 裡跑（[這一側的 handover](fm-board/spec/handover.markdown) 第 2 節）。
  那個 PR 合併進 `carry` 之後，在主 home 跑 `/updatefirstmate`。
- **fork 自己的修正進了 `carry`**：在主 home 跑 `/updatefirstmate`。
- 上面兩種更新之後都一樣：下一個看板指令發現服務的程式版本或設定檔不同，會自動換掉舊服務（開 session 時的檢查只在替這個 home 補寫設定檔時換，其他時候只回報 `看板服務：在跑`）；`status` 出現「目前的程式是 …；下一個指令或 restart 會換成新版」時，也可以直接 `bin/myshape.sh restart`。
  **確認**：`status` 的 `程式版本：` 等於 `git -C <clone> rev-parse HEAD`，`bin/fm-board-vendor.sh --check` 印 `ok - …`。
- **看板改名成 myshape 的那一次更新**：已經過去了，每個跟著 `carry` 的 home 都搬完，搬家的指令與改名前的名字的處理也拿掉了。
  還有一個停在改名前的名字的 home 時，要先更新到中間的一個 commit、在那裡搬家，再更新到最新，步驟在 [rollout「之後怎麼更新」](fm-board/spec/rollout.markdown)。
- **看板改由設定檔接上 first mate 的那一次更新**（只有一次）：更新之前就設好的主 home 沒有 `config/myshape-aggregator.json`。
  更新後第一次開 session、或第一個 `bin/fm-board.sh tag`、`split`（first mate 派工與歸併時會跑）先到的那一個替它寫好；開 session 時換掉在跑的看板，印 `看板服務：已接上 firstmate，換上新的看板`，指令則在 stderr 印一行「看板的 aggregator 設定原本不在，已寫好：firstmate…」。不用手動做什麼。
  在那之前，舊的看板服務照舊執行 `bin/fm-board.sh`，要送出的照常送出。
  更新之後到那一刻之前，若先跑了 `bin/myshape.sh` 的指令（例如 first mate 照規則跑的 `summary`、`which`），看板會換成新版但還沒有設定檔：頁面上只多一行「沒有接上 aggregator（沒有 config/myshape-aggregator.json）…」，要送出的等著，`summary`、`which` 回「議題待查」；設定檔一寫好，下一個看板指令換上接上的看板，等著的各送一次（排程的通知過了期限的不送，頁面的寫入歷史記成「過期沒送」），自己就好了。
  **確認**：`bin/myshape.sh status` 有 `aggregator：已接上（first mate）` 與 `aggregator 設定：firstmate，feed bin/fm-board.sh，deliver bin/fm-board.sh`。
- **拿掉舊的要你動手的那一次更新**（只有一次）：看板自己存「要你動手」的項目之前，first mate 的要你動手是原因以 `動手：` 開頭的 captain hold；舊版的 first mate 把還開著的這種 hold 搬上看板，項目關掉時也關掉它的 hold。
  這一版兩件都拿掉了，連同檢查還有沒有這種 hold 的那個指令，所以要在更新之前檢查。
  更新之前，在還沒更新的主 home 跑舊版 `bin/fm-board.sh` 的 `adopt` 子命令（不帶參數），最後一行要是 `ok adopt 放上 0 個舊項目，還開著的舊 hold 0 個`。
  回 `fm-board.sh: 不認得的子命令：adopt（fm-board.sh --help 看用法）` 表示這台還在看板自己存項目之前的版本，從來沒搬過，它的這種 hold 更新之後照下面處理。
  更新之後還開著的這種 hold 不會消失：它是一個待決事項，看板在「等你決定」顯示它，問題是 `動手：` 開頭的原文；舊版搬上看板的項目照舊在「要你動手」，關掉它不再關它的 hold，那個 hold 就留在「等你決定」。
  看板把每個待決事項都畫成卡，不排隊（[contracts](myshape/spec/contracts.markdown) C10）。
  手動處理：做完那件事之後在看板上回答那個待決事項，答了就關掉；或請 first mate 用 `bin/myshape.sh todo add` 把它放成要你動手的項目，再回答那個待決事項。
  **確認**：沒有選篩選時（有篩選時按「這個篩選之外還有」那一行回到「全部」），「等你決定」裡沒有 `動手：` 開頭的待決事項；更新後的 `bin/fm-board.sh --help` 不再列 `adopt`。
  退回這一版之前的程式時，舊版又把還開著的這種 hold 搬上看板（[rollout「之後怎麼更新」](fm-board/spec/rollout.markdown)）。
- **作答帶問題的 SHA-256 的那一次更新**（只有一次）：看板送的每一個作答多帶第七欄，使用者看到的問題的 SHA-256；問題在回答之後改過時，那個作答記成失敗，不會用在新的問題上。
  順序不能反：每一個 home，遠端的 second mate 也算，都要先跑有 fork 那一半（guybeju/firstmate#141）的版本，看板才換成送第七欄的這一版。
  不認得第七欄的 `answers` 拒絕看板送去的每一個作答，記成失敗、頁面寫出原因，什麼都沒寫入（[port kit](fm-board/spec/port-to-a-fork.markdown) 第 2.6 節）。
  **確認**：更新之前，每個 home 的 `bin/fm-captain-hold.sh --help` 裡都有 `--question-sha256`。
- **狀態讀不懂的 agent 晚一點才提醒的那一次更新**（只有一次）：預設從立刻提醒改成 10 分鐘，而且要期限之後才開始的一次好的讀取仍然讀不懂才提醒（[lifecycle](myshape/spec/lifecycle.markdown) 第 1、5 節）。
  已經在用的看板存著自己的期限設定，新的預設碰不到它：更新後在首頁「更多」分頁的「期限設定」，把「狀態讀不懂的 agent」的提醒改成 10（分鐘），按〔存〕；交給你的期限不用改。
  更新當下已經是「狀態讀不懂」的卡可能重新計時一次：可能再提醒一次，交給你的 1 天也重新算。
  **確認**：那一列的提醒是 10，和列名後面括號裡的預設（`10／1440`）相同。
- **規則範本有變**：更新後 `bin/fm-board.sh rules` 會印 `和範本不同`；由使用者決定之後再跑一次 `bin/fm-board.sh install-rules`，再重開 session。
  有 second mate 時，先和第 8 節第 4 點一樣確認每個 home 都是 `相同` 再裝：新的規則可能用到只有新版程式才有的指令，例如共用規則從 v3 起叫 second mate 跑 `bin/fm-board.sh tag`，還沒更新的 home 沒有這支指令。
- **上游有新版**：只有在 fork 的維護者把上游的 `main` 合併進 `carry` 之後才會到你手上，之後就和「fork 有新版」一樣（[rollout「之後怎麼更新」](fm-board/spec/rollout.markdown)）。
  這台機器不用自己合併上游。
- `carry` 的推送與 base 是 `carry` 的 PR 會跑 fork 自己的 lint 檢查 [`carry-lint.yml`](.github/workflows/carry-lint.yml)，內容是 `bin/fm-lint.sh` 完整的兩個 partition；它只在 fork 的 Actions 開著時才會跑。
  `bin/fm-lint.sh` 每一次也跑 `tests/check-signals.sh`：任何一個測試沒經過守門 helper 就對算出來的目標送訊號（pid 檔、process group、照名稱或命令列找到的程序），lint 就失敗。
  它是 `carry` 的必要檢查：規則集 `carry-required-lint` 要求 `Lint 1` 與 `Lint 2` 通過才能進 `carry`，略過名單是空的。
  `Lint 1` 另外跑 `bin/fm-board-vendor.sh --check`，在那之前先用純 git 確認這支檢查程式本身就是 guybeju/myshape 在 `myshape.lock` 那個 commit 的那一份；所以和釘住的 commit 不同的副本進不了 `carry`。
  這一步要連得到 github.com，讀的是公開的 guybeju/myshape，不帶權杖。
  改這個 workflow 的 job 名稱或它的 matrix 會改掉這兩個檢查的名字，所以那個修改合併之前，要先由 repository 的擁有者改好規則集。
  上游的 CI 只在 `main` 上跑，在 fork 上是停用的，所以上游的測試套件不會在 `carry` 上自動跑。
  base 是 `carry`、又改到看板或它用到的檔（列在那個檔的 `paths:`）的 PR，另外會跑看板的測試 [`carry-board-tests.yml`](.github/workflows/carry-board-tests.yml)：`bin/fm-board-vendor.sh --check`、`fm-board/test`、`dispatch-plan/test` 與這一頁的檢查 `tests/fork-setup-guide.sh`，在 GitHub 的機器上跑，不在這台機器上。
  看板自己的測試（`myshape/test`、`check-dist.sh`，以及單元測試、型別、lint、格式的檢查）在 guybeju/myshape 的 CI 上跑，不在 `carry` 上。
  這個檢查只供參考，不是合併的必要條件；沒改到那些檔的 PR 不會出現這個檢查。
  任何一個測試印出 `skip:` 時這個檢查就算失敗，job summary 列出每一個 `NOT RUN:`。
  它用的 `tasks-axi` 鎖在只給 CI 用的 `ci-tools/board-tests/`。
- **退回較舊的版本或退回上游**：沒有定好的步驟。
  要退回較舊的看板或 first mate 這一側，開一個同步 PR 鎖到 guybeju/myshape 較舊的 commit，不要手動退 vendor 進來的檔。
  退版之前先備份 `data/topics.json`，舊版存檔時會丟掉後來才加的欄位（rollout「之後怎麼更新」）。
  要退回看板改名成 myshape 之前的程式，要先退到改名之後、拿掉搬家指令之前的一個 commit，在那裡把每個搬過的 home 搬回舊名字，再往前退：舊的程式只認舊的名字；步驟在 [rollout「之後怎麼更新」](fm-board/spec/rollout.markdown)。
  要退回看板經 `bin/fm-board.sh feed` 與 `deliver` 讀寫之前的程式，先跑 `bin/myshape.sh stop`，把 `state/myshape/audit.jsonl` 移到別處，再退程式：舊的程式讀不懂這一版寫的寫入紀錄，頁面上的寫入歷史會從空的開始。
  退回看板自己存「要你動手」的項目之前的程式時，看板上的項目不會顯示，只剩 backlog 裡還開著的舊 hold；`data/myshape/todos.json` 留著，回到新版時項目又會出現。
  退回項目沒有步驟之前的版本時，舊版不顯示步驟，下一次存 `data/myshape/todos.json` 會丟掉每個項目的 `steps`；回到新版時要重跑那些 `todo add`。
  不想讓看板執行任何程式時，在 `config/myshape-aggregator.json` 放一個空檔（`: > config/myshape-aggregator.json`）再跑 `bin/myshape.sh restart`：看板照常顯示與存檔，要送出的等著；只刪掉那個檔不夠，下一次開 session 或下一個 `bin/fm-board.sh tag`、`split` 會把它寫回來，而它們從不換掉已經在那裡的檔。要接回去，刪掉空檔、跑 `bin/fm-board.sh bind`，再 restart，等著的各送一次（排程的通知過了期限的不送，頁面的寫入歷史記成「過期沒送」）。
  退回看板經設定檔接上 aggregator 之前的程式時，看板又只執行寫死的 `bin/fm-board.sh`；`config/myshape-aggregator.json` 與 `data/myshape/confirmations.json` 留著，舊版不讀。
  退回看板有 hashtag 之前的程式時，舊版不讀 `data/myshape/hashtags.json`，所以什麼都不會丟；檔案留著，回到新版時 hashtag 又會出現。
  退回視圖沒有 `order` 之前的版本時，舊版下一次存 `hashtags.json` 會丟掉每個視圖的排列，回到新版時那些視圖是照優先順序；頁面記在 `localStorage` 的不受影響。
  退回 hashtag 設定沒有 `aggregator_must_mark_new`（aggregator 開新的 hashtag 要明說）之前的版本時，舊版下一次存 `hashtags.json` 會丟掉這個設定，也不要求 `--new`；回到新版時它是預設的「要」，關掉過的要在頁面上再關一次。
  舊版不認得 `--new` 與 `--new-hashtag`，用了是用法錯。
  退回看板替卡計時之前的程式時，舊版不讀 `data/myshape/lifecycle.json`；檔案留著，回到新版時照檔裡的接著算（[lifecycle](myshape/spec/lifecycle.markdown) 第 6 節）。
  退回卡回到提醒過的狀態不再提醒之前的程式時，舊版不讀 `data/myshape/lifecycle.json` 裡每張卡的 `left`，下一次存這個檔時把它丟掉；回到新版時，退版之前提醒過的卡在 2 小時內回到那個狀態，可能再提醒一次。
  退回看板送缺摘要的筆記之前的程式時，舊版不讀 `data/myshape/summary-gaps.json`；檔案留著，回到新版時看板照檔裡那一刻找缺的摘要，不重新開始算。
  退回看板有排程之前的程式時，舊版不讀 `data/myshape/schedules.json`，有排程的議題在那裡只是「暫緩」佇列（舊版頁面上叫「待辦」）裡的一般議題，所以什麼都不會丟；檔案留著，回到新版時排程又會出現。
  退回議題有週期標記（`bin/myshape.sh recurring`）之前的程式時，舊版下一次存 `data/topics.json` 會丟掉每個議題的 `recurring`；有標記的議題留在「暫緩」，舊版把它當成一般的暫緩議題，畫在「暫緩」欄；回到新版時要重跑那些 `recurring`。
  退回看板有排程的時鐘之前的程式時，時鐘跟著停了，看板不再自己送排程的通知；寫入歷史裡記成 `expired`（過期沒送）的那幾筆，舊版不認得，頁面上顯示原文 `expired`，也不會接著送。
  回到這一版時，時鐘從上一次檢查到的那一刻往後看，每個排程只看最近的那一場：時段整個過去了的照 `missed` 設定處理，預設是每個排程送一則 `schedule.missed`（[contracts](myshape/spec/contracts.markdown) 第 3.9 節）。
  退回看板有延後之前的程式時，舊版不讀 `data/myshape/snoozes.json`，延後的卡回到原來的段落、算進數字；檔案留著，回到新版時還沒到期的又會列在「已延後」。
  退回排程有結束日期之前的程式時，舊版把結束了的排程讀成暫停，下一次存 `data/myshape/schedules.json` 會丟掉 `until`、`ended_notice`、`end_notice` 與 `keep_runs`；回到這一版時，那個排程還是暫停，這幾個設定回到預設。
  退回一場的結果沒有連結、子項目與時長之前的程式時，舊版不顯示它們，下一次存 `data/myshape/schedules.json` 會丟掉每一場的 `link`、`parts` 與 `duration_s`；回到新版時那幾場只剩結果與 note。
  舊版不認得 `schedule close` 的 `--link` 與 `--parts`，用了是用法錯。
  退回 `schedule close` 不檢查連結之前的程式時，`data/myshape/schedules.json` 裡的東西都不會丟：存下的 `data/…` 報告在舊版的頁面上只是文字，`--link` 又收任何一行；那段時間存下的別的路徑，回到新版後仍照文字顯示，打不開。
  退回排程沒有備註之前的程式時，舊版不顯示備註、通知也不帶它，下一次存 `data/myshape/schedules.json` 會丟掉每個排程的備註；要留著就在退版之前用 `bin/myshape.sh list --json` 抄下來，回到新版再用 `bin/myshape.sh schedule note` 寫回去。
  舊版不認得 `schedule note`，用了是用法錯。
  退回排程有「現在跑一次」之前的程式時，舊版把臨時的場次當成一般的場次，所以開著的那一場接下之後，下一場可能晚開或算成錯過；下一次存 `data/myshape/schedules.json` 會丟掉每一場的 `asked_by`，回到新版時那幾場仍當成一般的場次。
  舊版不認得 `schedule run`，用了是用法錯。
  退回待決事項的每個選項有自己的結果之前的程式時，舊版不讀 `option_results`，每個選項又照整張卡的設定：答了會放行工作的卡，按「先不要」也放行。
  還沒送完的延後作答記成失敗，原因是「mode 只能是 done 或 release」，什麼都沒改；在頁面上忽略它，再答一次。
  已經延後的待決事項日期照舊，舊版把它顯示成答了但還開著，到了期限會提醒 first mate。
  共用規則要跟著退回沒有 `--option` 的版本（[rollout「之後怎麼更新」](fm-board/spec/rollout.markdown)）。
  退回作答帶問題的 SHA-256 之前的看板時不用另外做什麼：舊版不送第七欄，作答照舊套用，只是問題在回答之後改過時，那個答案又會用在新的問題上。
  fork 要退回沒有 guybeju/firstmate#141 的版本時，先退看板，不然看板送去的每一個作答都會被拒絕。
  退回沒有公布跑分之前的程式時，舊版不讀也不改 `data/myshape/machine-scores.json`，填過跑分的機器又寫「還沒測速」；檔案留著，回到新版時填過的都還在。
  舊版不認得 `machine score`，用了是用法錯。
  退回「機器」分頁的工作照狀態分組之前的程式時，`state/fm-board/agents/` 可以留著，舊版不讀。
  退回看板有「機器」分頁之前的程式時，`state/fm-board/machines.json` 與 `state/fm-board/machines.lock/` 可以留著，舊版不讀。

## 8. 有 second mate 時

只有一台機器、沒有 second mate 的話，這一節可以跳過。
second mate 本身怎麼佈建照上游：同機的見 [secondmate-provisioning 技能](.agents/skills/secondmate-provisioning/SKILL.md)，遠端的見 [remote-secondmates](docs/remote-secondmates.md)。
看板要多做的事與順序在 [rollout「步驟」](fm-board/spec/rollout.markdown)，順序不能換：

1. **每台遠端機器的 code root 先跟到 `carry`**（是 code root，不是 second mate 的 home）。
   code root 要有一個指向 fork 的 remote，並寫自己的 `config/self-update-source`，第一個字是那個 remote 在那台機器上的名稱。
   這個檔不繼承，每台都要自己寫，而且要常駐。
   rollout 第 2 步寫的是另外加一個叫 `fork` 的 remote，寫 `fork carry`；code root 若是從 fork clone 的，指向 fork 的就是 `origin`，要寫 `origin carry`（rollout R-1 的結果）。
   **確認**：在那台機器的 code root 跑 `git fetch <remote> carry`，exit 0（rollout R-3）。
2. **主 home 才寫 `config/self-update-source`、跑 `/updatefirstmate`**（第 3 步）。
   這一步一定在上一步之後：主 home 一旦跟到 `carry`，每次 session 開始都要求遠端 home 對齊到主 home 的 commit，遠端 code root 拿不到那個 commit 時，那個 home 的同步會一直被跳過。
   同機的 second mate 會自動跟到主 home 的 commit；遠端的 code root 依自己的 `self-update-source` 前進，home 再對齊到 code root。
   更新後照輸出的 `restart-secondmates:` 重啟 second mate（updatefirstmate 技能第 3 步）。
3. **每個 home 開帳本**：同機的是 `bin/fm-board.sh --in-home <id> setup`，遠端的是 `bin/fm-on.sh <id> fm-board.sh setup`。
   遠端那一行能跑、回 `ok setup …`，就表示那台已經跟到有 `fm-board.sh` 的 `carry`（rollout R-1）。
   second mate 的 home 不跑看板，所以 `setup` 在那裡不寫看板的設定檔，另印一行 `ok bind secondmate home 不跑看板，不寫 aggregator 設定`。
4. **確認每個 home 都在同一版**：打開看板停留一分鐘以上（讓遠端輪到一次），`bin/myshape.sh status` 的每一行 `home <id>：` 都要是 `相同`。
   `無法回報`、頁面上那個 home 的橫幅寫 `還沒換到 fork`，表示那台遠端還沒跟到 `carry`：停在這裡，不要做下一步，也不要拿掉任何一邊的 `config/self-update-source`，記下那台的更新錯誤訊息再處理（rollout R-1）。
   `無法回報`、橫幅寫「這個 home 的 first mate 缺少封存 blocker 的修正：…」是另一回事：那個 code root 的 `bin/fm-fleet-snapshot.sh` 沒有封存 blocker 的修正，不是還沒跟到 `carry`；同樣停在這裡，照第 5 步的「不對時」處理。
5. **最後才裝規則**（第 6 步）：共用的那段規則會叫每個 second mate 跑 `fm-board.sh` 與 `fm-dispatch-plan.sh`，所以要等上一步全過。
   裝完重開主 first mate 的 session；second mate 在主 home 下一次啟動檢查把共用檔傳過去之後重啟。
6. **有遠端的 second mate 時，讓主 home 把佇列送過去**。
   second mate 派工前跑的 `fm-dispatch-plan.sh order` 照看板的高、一般、暫緩排，它的 `bin/fm-board.sh tag` 也照同一份清單檢查議題 id；同機的直接讀主 home 的議題檔，這一步不用做。
   遠端的那台讀不到主 home 的檔，由主 home 的 watcher 每 5 分鐘跑一次固定的檢查，把一份佇列副本送過去（[dispatch-plan 的說明](dispatch-plan/spec/dispatch-plan.markdown)）。
   主 home 在看板上把那台的 task 拖到某個議題、或把 backlog 項目交給那台之前，也會先把副本單獨送給那一台，所以剛建的議題不用等下一輪。
   在主 home 跑：
   ```
   printf '#!/usr/bin/env bash\nexport FM_HOME=%q\nexec %q queues-push --check\n' "$PWD" "$PWD/bin/fm-dispatch-plan.sh" > state/dispatch-queues.check.sh
   chmod 700 state/dispatch-queues.check.sh
   bin/fm-check-register.sh dispatch-queues
   bin/fm-dispatch-plan.sh queues-push
   ```
   檢查的內容只是呼叫這支指令，所以之後更新程式不會改到它，不用重新登記。
   **確認**：登記那一行印 `registered: state/dispatch-queues.check.sh`；`queues-push` 對每個遠端 second mate 印一行 `<id>：已送出（<時間>）`。
   然後 `bin/fm-on.sh <id> fm-dispatch-plan.sh order` 的第一行是 `照主 home 推來的佇列副本（<時間>，<幾> 分鐘前）。`，時間是剛才那一次送出的時間。
   **不對時**：
   - `<id>：送不出去（…）`：括號裡是原因，例如連不到那台；下一輪會再試。
   - `<id>：那邊還不能收副本（…）`：那台的 code root 還沒更新到有 `queues-in` 的版本，回第 1 與第 4 點；之後每小時再試一次。
   - 只有主 home 有 session 在跑時 watcher 才會送；沒有 session 的時候，遠端照最後一份副本排，`order` 的第一行寫出副本多舊，超過一小時會多一句提醒。
     副本超過一小時時，遠端的 `tag` 不再拿它檢查，照給的 id 寫入並說沒有檢查。
     同一台超過一小時沒送到時，主 first mate 會收到一則通知，同一段時間只有一則。
   - 不要了就跑 `bin/fm-check-unregister.sh dispatch-queues`。
7. **有遠端的 second mate 時，確認主 home 讀得到那台機器**。
   主 home 的 `machines`（第 6 步）對 `data/secondmates.md` 裡每個在別台的 second mate 跑 `bin/fm-on.sh <id> fm-dispatch-plan.sh machine --json`，最多等 20 秒；那台的專案上限寫在那台最上層的 home 的 `config/project-capacity`。
   **確認**：在主 home 跑 `bin/fm-on.sh <id> fm-dispatch-plan.sh machine --json`，印一份 JSON，`schema` 是 `fm-dispatch-machine.v1`；`bin/fm-dispatch-plan.sh machines` 裡那台的區塊是 `可以加` 或 `先等`。
   **不對時**：那台的區塊是 `<id> 那台：不知道（<原因>）；不算也不轉交。`，那台這一輪不算。
   原因是 `那邊的 fm-dispatch-plan.sh 還沒有 machine（回 2）` 時，那台的 code root 還沒更新到這一版，回第 1 與第 4 點；`連不到（fm-on.sh 回 255）` 時照 [remote-secondmates](docs/remote-secondmates.md) 查主 home 到那台的連線。

之後新增的遠端 second mate：在那台機器手動 clone code root 之後先做上面的第 1 點，再照上游的流程佈建 home；不把已經存在的 `origin` 改成指向 fork（rollout「之後怎麼更新」）。

**會停掉 Mac 上 second mate、或讓它的伺服器離開登入 session 的 Herdr 操作**：遠端 second mate 跑在 Firstmate 在 Mac 上起的 Herdr 伺服器裡（主 code root 的是 `fm-remote` session，[remote-secondmates「How the Herdr launch agent starts its server」](docs/remote-secondmates.md#how-the-herdr-launch-agent-starts-its-server)）。
伺服器一停，裡面每個 pane 都結束，second mate 也停了；伺服器換成不是在登入 session 起的程序時，裡面的 pane 讀不到登入鑰匙圈。
要看 second mate 在做什麼，從主 home 用 `bin/fm-peek.sh`，不要直接接進那個 session。
下表的「救回」都是同一套：沒有 second mate 正在啟動或復原時，跑 `bin/fm-on.sh <id> fm-remote-doctor.sh`，照它的 `action:` 做，需要時再跑 `bin/fm-on.sh <id> fm-remote-doctor.sh --fix`（[Repair with --fix](docs/remote-secondmates.md#repair-with---fix)），然後請 first mate 重新啟動那個 second mate（[Launch or recover](docs/remote-secondmates.md#launch-or-recover)）。
那個 session 裡還有 pane 時，`--fix` 不會動伺服器，要先請 first mate 停下 second mate。

| 操作 | 現在對 second mate 的影響 | 改做什麼、怎麼救回 |
| --- | --- | --- |
| `herdr machine add`，問要不要重啟時答 y | 現在的伺服器是 session leader，Herdr 應該不會再問（Mac 上真的伺服器量過是 session leader，對它跑 `machine add` 還沒驗過）；問了就表示那台的伺服器不是照現在的方式起的，這時答 y 會停掉它，換上一個從 SSH 起、讀不到登入鑰匙圈的伺服器 | 答 N（預設就是 N），告訴 first mate；doctor 不檢查伺服器是不是 session leader |
| `herdr --remote`（Herdr 自己的 SSH 接入） | 伺服器沒在跑時從 SSH 起一個，裡面的 pane 讀不到登入鑰匙圈；對正在跑的伺服器會不會要求重啟，現在的起法下沒有驗過 | 不要對那個 session 用；被它起了伺服器就救回，`--fix` 會換回 launch agent 起的伺服器 |
| live handoff（`--handoff`） | 換掉伺服器的程序；launch agent 跟著舊程序結束，Firstmate 證明不了新的程序是在登入 session 起的，doctor 把它當成外來的伺服器 | 不要用；用了就救回 |
| `herdr update` | 可能停掉或換掉伺服器（這個 fork 沒有驗過） | second mate 在跑時不要做；做了就救回 |
| `herdr server stop` | 停掉伺服器；launch agent 把正常結束當成做完，不會自己再起 | 不要用（[herdr-backend「Destructive lab safety」](docs/herdr-backend.md#destructive-lab-safety)）；用了就救回 |
| `herdr session stop` | 同上：伺服器停掉，launch agent 停著不再起 | 不要用；用了就救回 |

## 這一頁怎麼保持正確

看板與 first mate 這一側的修改（程式、指令、規則範本、需要的工具）都在 guybeju/myshape 做。
把一個 commit 帶進 `carry` 的同步 PR 要對照這一頁、在同一個 PR 裡改掉不一致的地方，PR 說明裡寫出這一頁查過了、改了什麼。
這條規則記在 first mate 這一側的 [handover](fm-board/spec/handover.markdown) 第 2 節。

`tests/check-fork-setup.sh` 自動檢查這一頁的一部分。
它屬於 fork，不 vendor，跟著這一頁放在 fork 裡；[`carry-board-tests.yml`](.github/workflows/carry-board-tests.yml) 把它的測試 `tests/fork-setup-guide.sh` 當成單獨的一個 stage 跑：

- 每個相對連結指到的檔案存在（不檢查 `#` 後面的段落錨點）。
- 提到的每支 `bin/fm-*.sh` 與 `bin/myshape.sh` 存在而且可以執行。
- `myshape.sh`、`fm-board.sh`、`fm-dispatch-plan.sh` 後面接的每個子命令都列在那支指令開頭的用法裡。
- 提到的每個 `config/<名稱>`（連副檔名）都出現在 `bin/` 的某支腳本裡，或是看板編譯好的 `myshape/dist/` 從 config 目錄讀它。
- 寫成 `/<技能>` 或「`<名稱>` 技能」的，在 `.agents/skills/` 底下都有那個技能。
- 寫在 `captain.md` 與 `captain-shared.md` 後面的版本（例如 `（v11）`）等於 `fm-board/rules/` 裡範本的版本。

只能靠人或 agent 讀過才能確認的：

- 步驟的順序與理由，和 rollout 是否一致。
- 每一步「確認」寫的輸出是否還是程式現在印的字。
- 平台那一節是否和 handover 第 3 節一致。
- 指到上游文件的段落錨點是否還在，上游文件的內容是否還支持這裡的說法。
- 需要的工具是否變了（上游的工具清單或看板的 `node` 版本）。
