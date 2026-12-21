import 'package:material_ui/material_ui.dart';

import 'choice_bar.dart';
import 'motion.dart';

/// A settings card whose body folds away under a header row with a
/// chevron. The body is built only while it is open or still moving, so a
/// folded body costs nothing (nor do its rebuilds). Opening and closing
/// slide like [ChoiceBar] and snap under reduced motion.
class FoldSection extends StatefulWidget {
  const FoldSection({
    super.key,
    required this.title,
    required this.titleStyle,
    required this.expanded,
    required this.onChanged,
    required this.builder,
  });

  final String title;
  final TextStyle titleStyle;
  final bool expanded;
  final ValueChanged<bool> onChanged;
  final WidgetBuilder builder;

  @override
  State<FoldSection> createState() => _FoldSectionState();
}

class _FoldSectionState extends State<FoldSection>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: ChoiceBar.slide,
    value: widget.expanded ? 1 : 0,
  );
  late final Animation<double> _size = CurvedAnimation(
    parent: _anim,
    curve: Motion.enter,
    reverseCurve: Motion.enter.flipped,
  );

  @override
  void didUpdateWidget(FoldSection old) {
    super.didUpdateWidget(old);
    if (old.expanded == widget.expanded) return;
    final target = widget.expanded ? 1.0 : 0.0;
    if (Motion.reduced(context)) {
      _anim.value = target;
    } else if (widget.expanded) {
      _anim.forward();
    } else {
      _anim.reverse();
    }
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.titleStyle.color;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MergeSemantics(
          child: Semantics(
            button: true,
            expanded: widget.expanded,
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => widget.onChanged(!widget.expanded),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 32),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(widget.title, style: widget.titleStyle),
                    ),
                    RotationTransition(
                      turns: Tween(begin: -0.25, end: 0.0).animate(_size),
                      child: Icon(
                        Icons.expand_more_rounded,
                        size: 20,
                        color: color,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        AnimatedBuilder(
          animation: _anim,
          builder: (context, _) => _anim.value == 0
              ? const SizedBox(width: double.infinity)
              : ClipRect(
                  child: Align(
                    alignment: Alignment.topCenter,
                    heightFactor: _size.value,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: widget.builder(context),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}
