import 'package:flutter/material.dart';

/// Big hold-to-talk button. Uses raw pointer events so a hold is never
/// mistaken for a scroll or long-press gesture.
class PttButton extends StatelessWidget {
  final bool enabled;
  final bool held;
  final bool onAir;
  final VoidCallback onPress;
  final VoidCallback onRelease;
  final double size;

  const PttButton({
    super.key,
    required this.enabled,
    required this.held,
    required this.onAir,
    required this.onPress,
    required this.onRelease,
    this.size = 230,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = !enabled
        ? scheme.surfaceContainerHighest
        : held
            ? Colors.red.shade600
            : scheme.primary;
    final label = !enabled
        ? 'NOT CONNECTED'
        : (held ? (onAir ? 'ON AIR' : 'KEYING…') : 'HOLD TO TALK');

    return Listener(
      onPointerDown: enabled ? (_) => onPress() : null,
      onPointerUp: enabled ? (_) => onRelease() : null,
      onPointerCancel: enabled ? (_) => onRelease() : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: color,
          boxShadow: [
            if (held)
              BoxShadow(
                  color: Colors.red.withValues(alpha: 0.6),
                  blurRadius: 40,
                  spreadRadius: 8),
          ],
        ),
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(held ? Icons.mic : Icons.mic_none, size: size * 0.3, color: scheme.onPrimary),
            const SizedBox(height: 8),
            Text(
              label,
              style: TextStyle(
                color: scheme.onPrimary,
                fontWeight: FontWeight.bold,
                letterSpacing: 1.2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
