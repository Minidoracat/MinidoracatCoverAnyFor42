# Minidoracat Cover Any Door & Window

用報紙、紙板箱、垃圾袋、床單、篷布或旗子遮住門和窗，玻璃門、推拉門、車庫門、空窗框都行，殭屍看不到裡面的你

Project Zomboid Build 42 MOD。

## 功能

- **能遮的地方**：窗戶、空窗框（自己蓋的也行）、有玻璃的門、推拉門和旁邊的固定玻璃、看得穿的車庫門
- **地圖 MOD 的門窗**：Community Tile Pack、PertsPartyTiles、Newburbs Tiles 這三包圖塊的，照實際大小遮，推拉門和火車車門也行
- **八種材料**：報紙、紙板箱、垃圾袋要 1 或 2 份（看開口大小）加 1 格膠帶；床單、篷布固定 1 張，遊戲原本的三種旗子固定 1 面，都不用膠帶。擋視線的效果都一樣
- **掀開一角**：折下一塊，從眼睛的高度往外看；這時殭屍也看得到你
- **整排貼上**：整扇車庫門，或推拉門那一整面玻璃，右鍵一次貼完
- **撕下拿回材料**：報紙拿不回來，其他都拿得回來。門窗被打壞時，報紙以外的材料會掉在地上；燒掉就沒了
- **破窗**：玻璃破了報紙會掉，其他材料留著，也能拿來補破窗
- **沙盒選項**：材料份數、膠帶、花費的時間，以及報紙要不要貼在玻璃上
- 單人、多人都能用（伺服器和玩家都要裝）。不需要技能、工具，也不需要其他 MOD

### 限制

- 推拉門和車庫門要先關上才能遮，打開的時候看不到遮布
- 掀開之後想用滑鼠蓋回去，要點還貼著的地方；點在洞裡會點到後面的窗。用右鍵選單或 Shift＋互動鍵不受影響
- 已經有窗簾或床單的窗要先拆掉；很多民宅的窗本來就有窗簾
- 圍籬門、不透光的門，和地圖 MOD 的車庫門不能遮
- 地圖 MOD 的鐵絲網門和聖誕玻璃門只遮得到上半，少數造型特殊的窗框會露出邊；推拉門要一片一片貼，不能整排貼上
- 其他圖塊包的窗貼小窗大小的遮布，門只遮上半
- 遮布只擋視線，擋不住殭屍打破窗戶爬進來
- 用第一人稱 MOD（Project Viewpoint）的視角玩時，窗和空窗框上的遮布看得到，玻璃門上的會畫成床單，推拉門和車庫門上的看不到；擋視線都照常
- 移除 MOD 之後，遮布會變成原版的窗簾和床單，照樣擋視線；想拿回材料，移除前先撕下來

## 安裝

- Steam Workshop：https://steamcommunity.com/sharedfiles/filedetails/?id=3864401893
- 手動安裝：把 `MOD/MinidoracatCoverAnyFor42/Contents/mods/MinidoracatCoverAnyFor42` 複製到 `%USERPROFILE%\Zomboid\mods\` 並將資料夾改名為 `MinidoracatCoverAnyFor42`

## 開發

- `link_workshop.bat`：手動同步、唯讀狀態與歸檔卸載；MOD 以實體副本放入 `Zomboid\Workshop\` 與 `Zomboid\mods\`，不使用目錄連結
- `PZ_Test.bat`：暗色點選視窗，啟動前增量同步目前 MOD 與家族依賴；首次預設 no-Steam，之後記住各專案的選擇。需要換檔但遊戲仍在執行時拒絕同步與新啟動，不停止既有遊戲；完整驗證與資料邊界見 `../pz-family-docs/tools.md`
- `Publish_Workshop.bat`：發布到 Steam Workshop（需 Steam 用戶端已登入；可選擇只更新內容／封面／簡介；首發仍走遊戲內上傳器）

## 授權

程式碼是 MIT（`LICENSE`）。窺視的動畫由原版角色動畫改作，不在 MIT 內，見 `LICENSE-ASSETS.md`。

## 版本

版本號格式：`{PZ 版本}-{mod 版本}`（例 `42.23.0-0.1.0`），詳見 [CHANGELOG.md](CHANGELOG.md)。

## 作者

Minidoracat — [Discord](https://discord.gg/Gur2V67) | [Twitch](https://www.twitch.tv/minidoracat)
