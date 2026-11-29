import 'package:flutter/material.dart';

class ScrollableStatus extends StatelessWidget {
  const ScrollableStatus({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
                child:
                    Padding(padding: const EdgeInsets.all(24), child: child)),
          ),
        ],
      );
}
