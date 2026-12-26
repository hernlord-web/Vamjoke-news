import 'package:flutter_test/flutter_test.dart';
import 'package:vamjoke_news/domain.dart';

void main() {
  test('tracking query is removed without losing story identifier', () {
    expect(
      cleanArticleUrl('https://news.site/story?id=12&utm_source=x&gclid=z'),
      'https://news.site/story?id=12',
    );
    expect(
      storyKey(Uri.parse('https://www.site.com/a/?utm_source=x')),
      'site.com/a',
    );
    expect(
      storyKey(Uri.parse('https://site.com/a?id=2')),
      isNot(storyKey(Uri.parse('https://site.com/a?id=3'))),
    );
  });
  test('SSRF guards reject private networks and insecure remote endpoints', () {
    for (final value in [
      'http://api.example.com/v1/chat/completions',
      'https://127.0.0.1/v1',
      'https://192.168.0.4/v1',
      'https://[::1]/v1',
      'https://user:pass@example.com/v1',
      'https://169.254.169.254/latest',
      'file:///etc/passwd',
      'https://10.0.0.1',
    ]) {
      expect(safeApiEndpoint(value), isNull, reason: value);
    }
    expect(
      safeApiEndpoint('https://api.openai.com/v1/chat/completions'),
      isNotNull,
    );
    expect(
      safeApiEndpoint('http://localhost:11434/v1/chat/completions'),
      isNotNull,
    );
  });
  test('suggested topics and digest are bounded and deduplicated', () {
    expect(
      suggestions.map((t) => t.name),
      containsAll(['Local AI', 'Gaming', 'Free API', 'Asmongold']),
    );
    final now = DateTime.now();
    Article a(String id, String topic, String url) => Article(
      id: id,
      title: id,
      url: url,
      source: 's',
      published: now,
      created: now,
      topic: topic,
    );
    final list = [
      a('1', 'Local AI', 'https://a.test/x?utm_source=1'),
      a('2', 'Local AI', 'https://www.a.test/x'),
      a('3', 'Gaming', 'https://b.test/y'),
      a('4', 'Local AI', 'https://c.test/z'),
    ];
    expect(localDigest(list, 'Local AI', 1).map((e) => e.id), ['1']);
    expect(localDigest(list, 'Local AI', 10).map((e) => e.id), ['1', '4']);
    expect(lruCapacity(1000, 100), 10);
    expect(lruCapacity(1000, 100000), 2);
  });
}
