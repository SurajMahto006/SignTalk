import 'package:flutter/material.dart';

import '../theme/sign_talk_colors.dart';

/// Displays the official SignTalk logo image with preserved proportions and colors.
class SignTalkLogo extends StatelessWidget {
  const SignTalkLogo({
    super.key,
    this.size = 44,
    this.borderRadius = 12,
    this.padding = 2,
    this.showBorder = true,
  });

  static const String assetPath = 'assets/images/signtalk-logo.png';

  final double size;
  final double borderRadius;
  final double padding;
  final bool showBorder;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      padding: EdgeInsets.all(padding),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(borderRadius),
        border: showBorder
            ? Border.all(color: SignTalkColors.border, width: 1)
            : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: Image.asset(
        assetPath,
        fit: BoxFit.contain,
        semanticLabel: 'SignTalk logo',
      ),
    );
  }
}
