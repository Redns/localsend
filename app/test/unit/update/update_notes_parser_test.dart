import 'package:localsend_app/update/update_dialog.dart';
import 'package:localsend_app/update/update_notes_parser.dart';
import 'package:test/test.dart';

void main() {
  group('parseUpdateNotes', () {
    test('parses Chinese categorized sections (新增 / 更改 / 修复 / 移除) and footnotes', () {
      const markdown = '''
## LocalSend + Tailscale Discovery

基于上游 LocalSend `v1.19.2`。

### 新增
- **自动弹窗提醒**：检测到新版本后自动弹窗。
- 多源更新支持

### 更改
- 安装包文件名包含 `tailscale` 后缀

### 修复
- 修复 Windows 托盘占用导致安装卡住

### 移除
- 移除旧版卡顿下拉菜单

> 说明：Windows 与 Android 安装包为未签名构建。
''';

      final parsed = parseUpdateNotes(markdown);
      expect(parsed.introLines, ['基于上游 LocalSend `v1.19.2`。']);
      expect(parsed.sections, hasLength(4));
      expect(parsed.sections[0].category, UpdateNoteCategory.added);
      expect(parsed.sections[0].title, '新增');
      expect(parsed.sections[0].items, hasLength(2));
      expect(parsed.sections[1].category, UpdateNoteCategory.changed);
      expect(parsed.sections[1].title, '更改');
      expect(parsed.sections[2].category, UpdateNoteCategory.fixed);
      expect(parsed.sections[2].title, '修复');
      expect(parsed.sections[3].category, UpdateNoteCategory.removed);
      expect(parsed.sections[3].title, '移除');
      expect(parsed.footnotes, ['说明：Windows 与 Android 安装包为未签名构建。']);
    });

    test('parses English headings and strips decorative leading emojis', () {
      const markdown = '''
### ✨ Added
- Feature A

### 🔧 Changed
- Improvement B

### 🗑️ Removed
- Legacy option C
''';

      final parsed = parseUpdateNotes(markdown);
      expect(parsed.sections.map((s) => s.category).toList(), [
        UpdateNoteCategory.added,
        UpdateNoteCategory.changed,
        UpdateNoteCategory.removed,
      ]);
      expect(parsed.sections.map((s) => s.title).toList(), ['Added', 'Changed', 'Removed']);
    });

    test('infers categories from conventional commit bullets when no headings exist', () {
      const markdown = '''
- feat: add update dialog
- fix(windows): close tray before install
- remove: drop legacy flag
''';

      final parsed = parseUpdateNotes(markdown);
      expect(parsed.sections.map((s) => s.category).toList(), [
        UpdateNoteCategory.added,
        UpdateNoteCategory.fixed,
        UpdateNoteCategory.removed,
      ]);
      expect(parsed.sections[0].items, ['add update dialog']);
      expect(parsed.sections[1].items, ['close tray before install']);
      expect(parsed.sections[2].items, ['drop legacy flag']);
    });
  });

  group('UpdateDialog.formatDisplayTag', () {
    test('normalizes version tags to v-prefixed form', () {
      expect(UpdateDialog.formatDisplayTag('v1.19.2-tailscale.4', '1.19.2-tailscale.4'), 'v1.19.2-tailscale.4');
      expect(UpdateDialog.formatDisplayTag('1.19.2-tailscale.5', '1.19.2-tailscale.5'), 'v1.19.2-tailscale.5');
      expect(UpdateDialog.formatDisplayTag('', '1.19.2-tailscale.5'), 'v1.19.2-tailscale.5');
    });
  });
}
