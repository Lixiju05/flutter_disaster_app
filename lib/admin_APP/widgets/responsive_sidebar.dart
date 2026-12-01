import 'package:flutter/material.dart';

/// The existing visual pieces are retained; only the height allocation changes.
class ResponsiveSidebar extends StatelessWidget {
  final Widget header, menu, footer;
  const ResponsiveSidebar(
      {super.key,
      required this.header,
      required this.menu,
      required this.footer});
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, size) {
        if (size.maxHeight < 200)
          return SingleChildScrollView(
              child: Column(children: [header, menu, footer]));
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                  child: SingleChildScrollView(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [header, menu]))),
              footer,
            ]);
      });
}
