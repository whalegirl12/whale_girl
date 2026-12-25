import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/ui/widgets/knowledge_panel.dart';
class FakeKnowledgeApi extends LauncherApi {
 @override
 Future<List<Map<String, dynamic>>> contacts() async => [{'wxid':'test-user','name':'测试联系人','isGroup':false},{'wxid':'test-group@chatroom','name':'测试群','isGroup':true}];
 final entries = <Map<String, dynamic>>[];
 @override
 Future<LauncherApiResult> get(String path, {int timeoutSeconds = 10}) async => LauncherApiResult(ok: true, data: {'entries': entries});
 @override
 Future<LauncherApiResult> post(String path, Object? body, {int? timeoutSeconds}) async {
  final data = body as Map<String, dynamic>;
  if (path.endsWith('/save')) entries.add({...data, 'id': 'test-id', 'source': 'teaching', 'updatedAt': '2026-01-01'});
  return const LauncherApiResult(ok: true, data: {});
 }
}
void main() {
 testWidgets('knowledge manager saves and reads back a global teaching', (tester) async {
  final api = FakeKnowledgeApi();
  await tester.pumpWidget(LauncherTheme(colors: LauncherColors.dark(), config: const LauncherUiConfig(), child: MaterialApp(home: Scaffold(body: SingleChildScrollView(child: KnowledgePanel(api: api))))));
  await tester.enterText(find.byType(EditableText).first, '知识库测试内容');
  await tester.tap(find.text('新增知识'));
  await tester.pumpAndSettle();
  expect(api.entries.single['scope'], 'global');
  expect(find.text('知识库测试内容'), findsOneWidget);
  expect(find.text('操作已完成'), findsOneWidget);
 });
 for (final group in [false, true]) {
 testWidgets('knowledge picker saves ${group ? "group" : "person"}', (tester) async {
  final api = FakeKnowledgeApi();
  await tester.pumpWidget(LauncherTheme(colors: LauncherColors.dark(), config: const LauncherUiConfig(), child: MaterialApp(home: Scaffold(body: SingleChildScrollView(child: KnowledgePanel(api: api))))));
  await tester.tap(find.text(group ? '群聊' : '个人')); await tester.pumpAndSettle();
  await tester.tap(find.text(group ? '选择群聊' : '选择联系人')); await tester.pumpAndSettle();
  expect(find.text(group ? '测试联系人' : '测试群'), findsNothing);
  await tester.tap(find.text(group ? '测试群' : '测试联系人')); await tester.pumpAndSettle();
  await tester.tap(find.text('选择')); await tester.pumpAndSettle();
  await tester.enterText(find.byType(EditableText).first, '所选对象知识');
  await tester.tap(find.text('新增知识')); await tester.pumpAndSettle();
  expect(api.entries.single['scope'], group ? 'group' : 'person');
  expect(api.entries.single['key'], group ? '["wechat","test-group@chatroom"]' : '["wechat","test-user"]');
 });
 }
}
