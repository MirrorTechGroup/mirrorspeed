/// 「相关资源」外链条目（portal /api/app/links.json 下发）。
class AppLink {
  final String key;
  final String url;
  final String label;
  const AppLink({required this.key, required this.url, required this.label});

  factory AppLink.fromJson(Map<String, dynamic> j) => AppLink(
        key:   (j['key']   ?? '') as String,
        url:   (j['url']   ?? '') as String,
        label: (j['label'] ?? '') as String,
      );

  Map<String, dynamic> toJson() => {'key': key, 'url': url, 'label': label};
}
