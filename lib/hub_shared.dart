/// Shared V2 widgets used by the hub and the model pages.
library;

import 'package:flutter/material.dart';

import 'core/utilities/text.dart';
import 'ui.dart';

class HubTitle extends StatelessWidget {
  const HubTitle(this.title, this.subtitle, {super.key});
  final String title, subtitle;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, letterSpacing: -.4, color: cInk(context))),
            const SizedBox(height: 4),
            Text(subtitle, style: TextStyle(fontSize: 12.5, height: 1.45, color: cMuted(context))),
          ],
        ),
      );
}

class HubSectionLabel extends StatelessWidget {
  const HubSectionLabel(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 6),
        child: Text(
          text,
          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, letterSpacing: 1.3, color: cMuted(context)),
        ),
      );
}

class HubEmpty extends StatelessWidget {
  const HubEmpty({super.key, required this.icon, required this.title, required this.hint});
  final IconData icon;
  final String title, hint;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
        decoration: BoxDecoration(color: cPanel(context), borderRadius: BorderRadius.circular(18), border: Border.all(color: cLine(context))),
        child: Column(
          children: [
            Icon(icon, size: 30, color: cMuted(context)),
            const SizedBox(height: 10),
            Text(title, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: cInk(context))),
            const SizedBox(height: 5),
            Text(hint, textAlign: TextAlign.center, style: TextStyle(fontSize: 12, height: 1.45, color: cMuted(context))),
          ],
        ),
      );
}

/// Display text for formatted timestamps used on cards.
String hubAgo(DateTime t) => timeAgo(t);

/// Stadium-shaped filter chip (matches the shell's pills).
class HubPill extends StatelessWidget {
  const HubPill(this.label, {super.key, this.icon, this.active = false, this.onTap});
  final String label;
  final IconData? icon;
  final bool active;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final color = cViolet(context);
    return Material(
      color: active ? color.withValues(alpha: .14) : cPanel(context),
      shape: StadiumBorder(side: BorderSide(color: active ? color.withValues(alpha: .32) : cLine(context))),
      child: InkWell(
        onTap: onTap,
        customBorder: const StadiumBorder(),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[Icon(icon, size: 14, color: active ? color : cMuted(context)), const SizedBox(width: 5)],
              Text(
                label,
                style: TextStyle(fontSize: 12, fontWeight: active ? FontWeight.w600 : FontWeight.w500, color: active ? cInk(context) : cMuted(context)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Small uppercase label with an optional icon.
class HubTag extends StatelessWidget {
  const HubTag(this.label, {super.key, this.color, this.icon});
  final String label;
  final Color? color;
  final IconData? icon;
  @override
  Widget build(BuildContext context) {
    final color = this.color ?? cViolet(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[Icon(icon, size: 13, color: color), const SizedBox(width: 5)],
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color, letterSpacing: .1),
          ),
        ),
      ],
    );
  }
}
