# VibeDiff: bản thiết kế

Trạng thái: **đã duyệt** ngày 2026-12-17.

Mục nào ghi *(đề xuất)* là do Claude chọn, đã được duyệt cùng bản này.

## Vì sao làm

Claude Code viết code, còn bạn chỉ review. WebStorm quá nặng cho việc đó. VibeDiff là app macOS để chạy `claude` và đọc những gì nó vừa sửa, tốn ít RAM.

## Màn hình

```
┌ my-store-web ──────── [Chưa commit ▾] ── [1 cột | 2 cột | Cả file] ┐
├ Thay đổi (3) ──┬ src/auth/login.ts   +12 −4 ──┬ Terminal ──────────┤
│ src/auth       │ 10   10    const user = ...  │ ~/my-store-web     │
│  M login.ts    │ 11       - if (a) {          │ $ claude           │
│  A token.ts    │      11  + if (a && b) {     │ > sửa lỗi login    │
│ src/ui         │ ⋯ 48 dòng không đổi ⋯        │ ...                │
│  D old.scss    │ 60   60    return user       │                    │
└────────────────┴──────────────────────────────┴────────────────────┘
```

Kéo được độ rộng ba cột. Ẩn/hiện được cột trái và terminal.

## Có trong bản đầu

**Project**
- Mở thư mục bằng ⌘O, kéo thả, danh sách gần đây, hoặc `open -a VibeDiff <thư mục>`.
- Mỗi cửa sổ là một repo git, mở được nhiều cửa sổ. *(đề xuất)*
- Thư mục không phải repo git: terminal vẫn chạy, cột trái báo cần mở một repo. Thư mục cha chứa nhiều repo cũng vậy: phải mở từng repo bên trong. *(đề xuất)*

**Cột trái: file đã đổi**
- Gồm file sửa, thêm, xoá, đổi tên và file mới chưa `git add`. Bỏ qua file trong `.gitignore`.
- Tự cập nhật khi Claude sửa file, không cần bấm refresh.
- Chọn mốc so sánh: *(đề xuất)*
  - **Chưa commit** (mặc định): so với commit gần nhất.
  - **Từ lúc mở project**: so với commit tại lúc mở app, nên khi Claude tự commit thì thay đổi vẫn còn để xem.

**Giữa: xem code, chỉ đọc**
- Ba chế độ: diff một cột, diff hai cột, cả file.
- Đoạn không đổi được gập lại, bấm để mở.
- Trong dòng bị sửa, phần chữ khác nhau được tô đậm hơn.
- Tô màu JS, JSX, TS, TSX, CSS, SCSS, JSON. Loại khác hiện chữ thường.
- Bôi chọn, copy, tìm trong file (⌘F).
- Khi file đổi lúc đang đọc, giữ nguyên vị trí cuộn.

**Tìm trong project** (⇧⌘F): tìm theo chữ, bấm kết quả để mở file ở chế độ cả file.

**Phải: terminal**
- Mở shell mặc định trong thư mục project rồi tự chạy `claude`. Thoát `claude` thì vẫn còn shell.
- Đóng cửa sổ khi còn tiến trình đang chạy thì hỏi lại.

**Phím tắt** *(đề xuất)*

| Phím | Việc |
|---|---|
| ⌥↓ / ⌥↑ | thay đổi kế tiếp / trước đó, hết file thì sang file khác |
| ⌘] / ⌘[ | file kế tiếp / trước đó |
| ⌘1 / ⌘2 / ⌘3 | chuyển tới danh sách file / code / terminal |

Giao diện theo sáng/tối của hệ thống. Dùng font JetBrains Mono nếu máy có, không thì SF Mono. *(đề xuất)*

## Không làm

- Sửa code, gợi ý code, báo lỗi, Go to definition, index project. Đây là phần làm IDE nặng.
- Commit, stage hay hoàn tác từ giao diện. Nhờ Claude hoặc gõ trong terminal.
- Windows, Linux, App Store.

Để sau, nếu dùng thấy cần: cây toàn bộ file, mở nhanh theo tên, đánh dấu file đã xem, gửi dòng đang chọn sang Claude.

**Coi như thất bại** nếu app đủ tính năng nhưng nặng, giật khi cuộn, hoặc làm `claude` chạy lỗi.

## Tiêu chí đạt

| Đo gì | Mức đạt |
|---|---|
| RAM của riêng app (lệnh `footprint`), một project, diff file 10.000 dòng, sau khi cuộn hết file | ≤ 150 MB |
| Từ lúc file được lưu tới lúc hiện trên màn hình | ≤ 1 giây |
| Thời gian vẽ mỗi khung hình khi cuộn file 10.000 dòng | ≤ 8 ms |
| CPU khi không có gì thay đổi và terminal đứng yên | gần 0% |

RAM của `claude` không tính, vì đó là tiến trình riêng.

## Các cách đã cân nhắc

| Cách làm khung code | Kết luận |
|---|---|
| **Tự vẽ bằng AppKit, chỉ đọc** | **Đã chọn.** Nhẹ nhất. Phải tự làm diff, bôi chọn, copy, tìm kiếm |
| Nhúng Monaco | Nhanh xong nhất nhưng phải chạy thêm WebKit, trái mục tiêu ít RAM |
| Thư viện editor Swift | Mang theo phần soạn thảo không dùng tới, từng bị báo chậm với file lớn |

Rust + GPUI bị loại vì không cần chạy đa nền tảng, và tôi chưa tìm thấy component terminal sẵn có.

## Cách xây

Swift Package kèm Makefile, không có Xcode project, build được chỉ với Command Line Tools như MoonBar. Yêu cầu macOS 26, chip Apple.

| Phần | Nhiệm vụ |
|---|---|
| `VibeDiffCore` | Logic không dính UI, có test: đọc kết quả git, dựng các dòng diff, tô màu |
| `VibeDiff` | Cửa sổ, danh sách file, khung code, terminal |

Thư viện: SwiftTerm cho terminal; tree-sitter cho tô màu. Mã C của các bộ ngữ pháp chép thẳng vào repo và ghim phiên bản, kèm giấy phép.

**Luồng dữ liệu:** FSEvents báo có thay đổi → gom trong khoảng 0,3 giây → chạy `git` ở luồng nền → cập nhật danh sách, và file đang mở nếu nó đổi. Mỗi lúc chỉ chạy một lượt; có thay đổi mới thì xếp đúng một lượt chờ.

**Ràng buộc người làm phải giữ**
- Mọi lệnh git chạy với `GIT_OPTIONAL_LOCKS=0`. Thiếu nó, app có thể giữ `index.lock` và làm lệnh git của Claude thất bại.
- Dùng `--no-ext-diff --no-textconv`, để mở một repo không kéo theo việc chạy chương trình cấu hình trong repo đó.
- Danh sách file: `git diff --name-status -z -M <mốc>` cộng `git ls-files --others --exclude-standard -z`. Tìm kiếm: `git grep --untracked`.
- Repo chưa có commit nào: so với cây rỗng của git.
- Hỏi `git rev-parse` để biết thư mục git thật, vì với worktree nó nằm ngoài project. Theo dõi `HEAD`, `index` và `refs` ở đó; bỏ qua phần còn lại và `node_modules`.
- File có thể đổi giữa lúc đọc nội dung và lúc chạy diff. Nếu hai bên không khớp thì lấy lại, không hiện diff sai.
- Khung code có chiều cao dòng cố định, không tự xuống dòng, chỉ dựng chữ cho dòng đang thấy. Chỉ giữ nội dung file đang mở.
- File nhị phân hoặc trên 2 MB: hiện thông báo thay vì nội dung. Dòng trên 2.000 ký tự: cắt khi hiển thị và không tô màu.
- App mở từ Finder không có PATH của terminal, nên phải chạy shell ở chế độ login, đúng shell mặc định của người dùng (có thể là fish, không chỉ zsh).

**Khi lỗi:** git lỗi thì hiện nguyên văn lỗi ở cột trái và giữ danh sách cũ. Shell thoát thì terminal hiện nút mở lại.

## Rủi ro và thứ tự làm

1. **Thử hai phần rủi ro trước, code bỏ đi:**
   - Khung code: cuộn file 10.000 dòng có tô màu, đo theo tiêu chí trên.
   - Terminal: chạy `claude` trong SwiftTerm; gõ **tiếng Việt có dấu** bằng bộ gõ bạn đang dùng; xuống dòng trong ô nhập; dán nhiều dòng; đổi kích thước cửa sổ. Nếu không đạt thì chuyển sang libghostty.
2. Cửa sổ ba cột, mở project, terminal, danh sách file tự cập nhật.
3. Diff một cột, tô màu, phím tắt. Từ đây dùng được hằng ngày.
4. Diff hai cột, cả file, gập/mở đoạn, tìm kiếm, chọn mốc so sánh.
5. Đo lại theo tiêu chí, làm icon, đóng gói.

**Kiểm thử:** test tự động cho `VibeDiffCore`, dùng repo git tạo tạm với các trường hợp: sửa, thêm, xoá, đổi tên, file chưa add, tên file có dấu tiếng Việt và khoảng trắng, repo chưa có commit, worktree. Giao diện thì chạy app thật để kiểm tra.

## Để người làm tự quyết

Màu sắc cụ thể, cách nhớ đệm dòng chữ, cách chia file mã nguồn, thuật toán tìm phần chữ khác nhau trong một dòng, phiên bản thư viện cụ thể. Code, comment và commit viết bằng tiếng Anh.
