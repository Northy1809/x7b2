import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:smooth_app/database/dao_ownership_scan.dart';
import 'package:smooth_app/database/local_database.dart';
import 'package:smooth_app/helpers/haptics.dart';
import 'package:smooth_app/pages/owner/owner_correction_page.dart';
import 'package:smooth_app/pages/product/product_page/tabs/ownership/ownership_result_view.dart';
import 'package:smooth_app/query/product_query.dart';
import 'package:smooth_app/services/label_ocr.dart';
import 'package:smooth_app/services/label_operator_parser.dart';
import 'package:smooth_app/services/ownership_local_db.dart';
import 'package:smooth_app/services/ownership_service.dart';
import 'package:smooth_app/widgets/cal_kit.dart';
import 'package:smooth_app/widgets/cal_ui.dart';

/// Steps 2-4 of the fallback chain in `projects/ejerskab-app/BRIEF.md`: the
/// barcode itself wasn't recognised, so let the user photograph the package,
/// confirm/reject a vision guess at the brand, then run the normal ownership
/// chain on the confirmed name. Falls through to a manual text field at any
/// point that fails — this card must never end up blank.
class UnknownBarcodeOwnershipCard extends StatefulWidget {
  const UnknownBarcodeOwnershipCard({
    required this.barcode,
    this.labelOcr = const MlKitLabelOcr(),
    super.key,
  });

  final String barcode;
  final LabelOcr labelOcr;

  @override
  State<UnknownBarcodeOwnershipCard> createState() =>
      _UnknownBarcodeOwnershipCardState();
}

enum _Step {
  idle,
  guessingBrand,
  chooseOperator,
  brandGuessPending,
  manualInput,
  resolvingOwnership,
  ownershipGuessPending,
  resolved,
}

class _UnknownBarcodeOwnershipCardState
    extends State<UnknownBarcodeOwnershipCard> {
  final OwnershipService _service = OwnershipService();
  final TextEditingController _manualController = TextEditingController();

  _Step _step = _Step.idle;
  BrandGuess? _brandGuess;
  List<String> _operatorCandidates = const <String>[];
  BrandOwnerResult? _pendingOwner;
  late BrandOwnerResult? _resolvedOwner;
  late EthicsRating? _ethics;
  String? _activeBrand;
  int? _pendingScanId;
  String? _countryCode;
  String? _errorMessage;
  bool _hasManualText = false;

  /// Resolved once the widget is in the tree (never in `initState`, where
  /// the inherited `LocalDatabase` provider may not be reachable yet), so no
  /// handler below ever needs `BuildContext` after an `await`.
  DaoOwnershipScan? _scanDao;

  @override
  void initState() {
    super.initState();
    _manualController.addListener(() {
      final bool hasText = _manualController.text.trim().isNotEmpty;
      if (hasText != _hasManualText) {
        setState(() => _hasManualText = hasText);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scanDao ??= DaoOwnershipScan(context.read<LocalDatabase>());
  }

  @override
  void dispose() {
    _manualController.dispose();
    super.dispose();
  }

  String get _countryTag => _countryCode ??= ProductQuery.getCountry().offTag;

  Future<void> _takePhoto() async {
    final XFile? file = await ImagePicker().pickImage(
      source: ImageSource.camera,
      imageQuality: 80,
    );
    if (file == null || !mounted) {
      return;
    }
    setState(() {
      _errorMessage = null;
      _step = _Step.guessingBrand;
    });
    final List<String> operators = await _readOperators(file.path);
    if (!mounted) {
      return;
    }
    if (operators.isNotEmpty) {
      setState(() {
        _operatorCandidates = operators;
        _step = _Step.chooseOperator;
      });
      return;
    }
    final Uint8List bytes = await file.readAsBytes();
    final BrandGuess? guess = await _service.guessBrandFromImage(bytes);
    if (!mounted) {
      return;
    }
    if (guess == null) {
      setState(() {
        _errorMessage = 'Could not read the brand. Please type it.';
        _step = _Step.manualInput;
      });
      return;
    }
    setState(() {
      _brandGuess = guess;
      _step = _Step.brandGuessPending;
    });
  }

  /// On-device OCR + EU-label parser (art. 9(1)(h) 1169/2011: the operator's
  /// name must be printed on the pack). Empty list if nothing readable.
  Future<List<String>> _readOperators(final String path) async {
    try {
      final String text = await widget.labelOcr.readText(path);
      return LabelOperatorParser.candidates(text);
    } catch (_) {
      return const <String>[];
    }
  }

  /// The user picked which company on the label markets the product.
  Future<void> _chooseOperator(final String company) async {
    _pendingScanId = await _scanDao!.insertScan(
      barcode: widget.barcode,
      countryCode: _countryTag,
      source: OwnershipScanSource.manual,
      status: OwnershipScanStatus.pendingConfirmation,
      guessedName: company,
    );
    try {
      final OwnershipLocalDb db = await OwnershipLocalDb.load();
      final String? owner = db.ownerOfCompany(company);
      if (owner != null) {
        await _finishResolved(BrandOwnerResult(
          ownerCompany: owner,
          ownerChain: owner == company ? <String>[company] : <String>[company, owner],
          source: BrandOwnerSource.offlineDb,
        ));
        return;
      }
    } catch (_) {
      // Offline DB unavailable: fall through to the online chain.
    }
    await _resolveOwnership(company, labelFallback: true);
  }

  Future<void> _confirmBrandGuess() async {
    final BrandGuess? guess = _brandGuess;
    if (guess == null) {
      return;
    }
    _pendingScanId = await _scanDao!.insertScan(
      barcode: widget.barcode,
      countryCode: _countryTag,
      source: OwnershipScanSource.aiGuess,
      status: OwnershipScanStatus.pendingConfirmation,
      confidence: guess.confidence,
      guessedName: guess.brandName,
    );
    await _resolveOwnership(guess.brandName);
  }

  void _rejectBrandGuess() {
    if (_pendingScanId != null) {
      unawaited(
        _scanDao!.updateStatus(
          _pendingScanId!,
          OwnershipScanStatus.unresolved,
        ),
      );
    }
    setState(() {
      _brandGuess = null;
      _step = _Step.manualInput;
    });
  }

  Future<void> _lookupManualBrand() async {
    final String brand = _manualController.text.trim();
    if (brand.isEmpty) {
      return;
    }
    _pendingScanId = await _scanDao!.insertScan(
      barcode: widget.barcode,
      countryCode: _countryTag,
      source: OwnershipScanSource.manual,
      status: OwnershipScanStatus.pendingConfirmation,
      guessedName: brand,
    );
    await _resolveOwnership(brand);
  }

  /// Cache -> Wikidata -> AI fallback, in trust order. Cache and Wikidata
  /// hits are trusted enough to show (and, for Wikidata, cache) right away;
  /// an AI-fallback chain still needs an explicit human confirm before it is
  /// ever written to the shared cache, same as the "Ejerskab" tab.
  Future<void> _resolveOwnership(final String brand, {final bool labelFallback = false}) async {
    _activeBrand = brand;
    if (!mounted) {
      return;
    }
    setState(() => _step = _Step.resolvingOwnership);
    final String country = _countryTag;

    try {
      final OwnershipLocalDb db = await OwnershipLocalDb.load();
      final LocalOwnerResult? hit = db.lookup(barcode: widget.barcode, brands: brand, countryTags: <String>[country]);
      if (hit != null) {
        await _finishResolved(BrandOwnerResult(
          ownerCompany: hit.owner,
          ownerChain: hit.chain.isEmpty ? <String>[brand, hit.owner] : hit.chain,
          source: hit.source == LocalOwnerSource.user ? BrandOwnerSource.user : BrandOwnerSource.offlineDb,
        ));
        return;
      }
    } catch (_) {
      // Offline DB unavailable: continue with the online chain.
    }

    BrandOwnerResult? owner = await _service.getCachedOwner(
      brand,
      countryCode: country,
    );
    if (owner != null) {
      await _finishResolved(owner);
      return;
    }

    owner = await _service.lookupWikidata(brand);
    if (owner != null) {
      await _service.pushToCentralCache(brand, owner, countryCode: country);
      await _finishResolved(owner);
      return;
    }

    owner = await _service.lookupAiFallback(brand);
    if (owner != null) {
      if (!mounted) {
        return;
      }
      setState(() {
        _pendingOwner = owner;
        _step = _Step.ownershipGuessPending;
      });
      return;
    }

    if (labelFallback) {
      // The label itself is the legal answer: the operator printed on the
      // pack is the company the food is marketed under (EU 1169/2011 art. 8).
      await _finishResolved(BrandOwnerResult(
        ownerCompany: brand,
        ownerChain: <String>[brand],
        source: BrandOwnerSource.label,
      ));
      return;
    }

    if (_pendingScanId != null) {
      await _scanDao!.updateStatus(
        _pendingScanId!,
        OwnershipScanStatus.unresolved,
      );
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _errorMessage =
          'Could not find an owner for "$brand". Try another name.';
      _step = _Step.manualInput;
    });
  }

  Future<void> _confirmOwnershipGuess() async {
    final BrandOwnerResult? pending = _pendingOwner;
    final String? brand = _activeBrand;
    if (pending == null || brand == null) {
      return;
    }
    await _service.pushToCentralCache(
      brand,
      pending,
      countryCode: _countryTag,
    );
    await _finishResolved(pending);
  }

  void _rejectOwnershipGuess() {
    if (_pendingScanId != null) {
      unawaited(
        _scanDao!.updateStatus(
          _pendingScanId!,
          OwnershipScanStatus.unresolved,
        ),
      );
    }
    setState(() {
      _pendingOwner = null;
      _step = _Step.manualInput;
    });
  }

  Future<void> _finishResolved(final BrandOwnerResult owner) async {
    if (_pendingScanId != null) {
      await _scanDao!.updateStatus(
        _pendingScanId!,
        OwnershipScanStatus.resolved,
      );
    }
    final EthicsRating? ethics = await _service.getEthicsRating(
      owner.ownerCompany,
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _resolvedOwner = owner;
      _ethics = ethics;
      _step = _Step.resolved;
    });
  }

  @override
  Widget build(final BuildContext context) {
    final Widget child = switch (_step) {
      _Step.idle => _buildIdle(context),
      _Step.guessingBrand => const _Waiting(label: 'Reading the photo…'),
      _Step.resolvingOwnership => const _Waiting(label: 'Looking up the owner…'),
      _Step.chooseOperator => _buildChooseOperator(context),
      _Step.brandGuessPending => _buildBrandGuessPending(context),
      _Step.ownershipGuessPending => _buildOwnershipGuessPending(context),
      _Step.manualInput => _buildManualInput(context),
      _Step.resolved => _buildResolved(context),
    };
    // 28/12: one Cal card for every step, cross-faded, so the sheet keeps
    // its place while the answer comes in.
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(kCalSide, 16.0, kCalSide, 12.0),
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeIn,
        child: KeyedSubtree(key: ValueKey<_Step>(_step), child: child),
      ),
    );
  }

  Widget _buildIdle(final BuildContext context) {
    return _Panel(
      children: <Widget>[
        const _Heading(
          title: 'Find the owner anyway',
          body: 'The company behind a product is always printed on the back of the pack.',
        ),
        const SizedBox(height: 16.0),
        Row(
          children: <Widget>[
            Expanded(
              child: _ActionTile(
                icon: CupertinoIcons.camera_fill,
                label: 'Snap the back',
                primary: true,
                onTap: _takePhoto,
              ),
            ),
            const SizedBox(width: 10.0),
            Expanded(
              child: _ActionTile(
                icon: CupertinoIcons.keyboard,
                label: 'Type the brand',
                onTap: () => setState(() => _step = _Step.manualInput),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildChooseOperator(final BuildContext context) {
    return _Panel(
      children: <Widget>[
        const _Heading(
          title: 'Who is named on the label?',
          body: 'Pick the company the product is sold under.',
        ),
        const SizedBox(height: 14.0),
        for (final String company in _operatorCandidates)
          Padding(
            padding: const EdgeInsetsDirectional.only(bottom: 8.0),
            child: CalOption(
              onTap: () => _chooseOperator(company),
              child: Row(
                children: <Widget>[
                  const Icon(CupertinoIcons.building_2_fill, size: 18.0),
                  const SizedBox(width: 12.0),
                  Expanded(child: Text(company, maxLines: 2, overflow: TextOverflow.ellipsis)),
                  const Icon(CupertinoIcons.chevron_right, size: 15.0),
                ],
              ),
            ),
          ),
        const SizedBox(height: 4.0),
        _TextAction(
          label: 'None of these, let me type',
          onTap: () => setState(() => _step = _Step.manualInput),
        ),
      ],
    );
  }

  Widget _buildBrandGuessPending(final BuildContext context) {
    final BrandGuess guess = _brandGuess!;
    final ThemeData theme = Theme.of(context);
    final int percent = (guess.confidence.clamp(0.0, 1.0) * 100).round();
    return _Panel(
      children: <Widget>[
        Text(
          'Is the brand',
          style: theme.textTheme.bodyMedium?.copyWith(fontSize: 15.0, color: theme.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 2.0),
        Text(
          '${guess.brandName}?',
          style: theme.textTheme.headlineSmall?.copyWith(fontSize: 26.0, fontWeight: FontWeight.w700, letterSpacing: -0.5),
        ),
        const SizedBox(height: 14.0),
        Row(
          children: <Widget>[
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(3.0),
                child: LinearProgressIndicator(
                  value: guess.confidence.clamp(0.0, 1.0),
                  minHeight: 6.0,
                  backgroundColor: calFill(context),
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ),
            const SizedBox(width: 10.0),
            Text(
              '$percent % sure',
              style: theme.textTheme.bodySmall?.copyWith(fontSize: 13.0, color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
        const SizedBox(height: 18.0),
        _YesNo(onYes: _confirmBrandGuess, onNo: _rejectBrandGuess),
      ],
    );
  }

  Widget _buildOwnershipGuessPending(final BuildContext context) {
    final BrandOwnerResult guess = _pendingOwner!;
    return _Panel(
      children: <Widget>[
        const _Heading(
          title: 'Is this right?',
          body: 'Found online, not checked yet. Your answer helps everyone who scans it next.',
        ),
        const SizedBox(height: 16.0),
        OwnershipChainView(chain: guess.ownerChain),
        const SizedBox(height: 18.0),
        _YesNo(onYes: _confirmOwnershipGuess, onNo: _rejectOwnershipGuess),
      ],
    );
  }

  Widget _buildManualInput(final BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return _Panel(
      children: <Widget>[
        const _Heading(title: 'Which brand is it?', body: 'The big name on the front of the pack.'),
        if (_errorMessage != null) ...<Widget>[
          const SizedBox(height: 10.0),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(CupertinoIcons.exclamationmark_circle, size: 16.0, color: theme.colorScheme.onSurface),
              const SizedBox(width: 6.0),
              Expanded(
                child: Text(
                  _errorMessage!,
                  style: theme.textTheme.bodySmall?.copyWith(fontSize: 13.5, color: theme.colorScheme.onSurface),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 14.0),
        TextField(
          controller: _manualController,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.search,
          decoration: ownedFieldDecoration(theme, hint: 'For example Oreo', icon: CupertinoIcons.tag),
          onSubmitted: _hasManualText ? (_) => _lookupManualBrand() : null,
        ),
        const SizedBox(height: 12.0),
        FilledButton(
          onPressed: _hasManualText
              ? () {
                  Haptics.tap();
                  _lookupManualBrand();
                }
              : null,
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52.0)),
          child: const Text('Find the owner'),
        ),
      ],
    );
  }

  Widget _buildResolved(final BuildContext context) {
    final BrandOwnerResult owner = _resolvedOwner!;
    final EthicsRating? ethics = _ethics;
    return Column(
      children: <Widget>[
        _Panel(
          children: <Widget>[
            const _Heading(title: 'Who owns it'),
            const SizedBox(height: 14.0),
            OwnershipChainView(chain: owner.ownerChain),
            const SizedBox(height: 10.0),
            OwnershipSourceLine(source: owner.source),
          ],
        ),
        const SizedBox(height: 12.0),
        CalCard(
          padding: EdgeInsetsDirectional.zero,
          child: EthicsRatingSection(ownerCompany: owner.ownerCompany, ethics: ethics),
        ),
      ],
    );
  }
}

/// White Cal card holding one step.
class _Panel extends StatelessWidget {
  const _Panel({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: CalCard(
      padding: const EdgeInsetsDirectional.fromSTEB(18.0, 18.0, 18.0, 18.0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    ),
  );
}

class _Heading extends StatelessWidget {
  const _Heading({required this.title, this.body});

  final String title;
  final String? body;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          title,
          style: theme.textTheme.titleMedium?.copyWith(fontSize: 18.0, fontWeight: FontWeight.w600, letterSpacing: -0.3),
        ),
        if (body != null) ...<Widget>[
          const SizedBox(height: 4.0),
          Text(
            body!,
            style: theme.textTheme.bodyMedium?.copyWith(fontSize: 14.5, height: 1.35, color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ],
    );
  }
}

/// Square-ish tile with an icon over a label, as the + menu's tiles.
class _ActionTile extends StatelessWidget {
  const _ActionTile({required this.icon, required this.label, required this.onTap, this.primary = false});

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color back = primary ? theme.colorScheme.onSurface : calFill(context);
    final Color fore = primary ? theme.colorScheme.surface : theme.colorScheme.onSurface;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: PressScale(
        onTap: onTap,
        feedback: primary ? Haptics.open : Haptics.tap,
        child: Container(
          height: 92.0,
          padding: const EdgeInsetsDirectional.fromSTEB(14.0, 14.0, 14.0, 12.0),
          decoration: BoxDecoration(color: back, borderRadius: BorderRadius.circular(18.0)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(icon, size: 24.0, color: fore),
              const Spacer(),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(fontSize: 15.0, fontWeight: FontWeight.w600, color: fore),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _YesNo extends StatelessWidget {
  const _YesNo({required this.onYes, required this.onNo});

  final VoidCallback onYes;
  final VoidCallback onNo;

  @override
  Widget build(BuildContext context) => Row(
    children: <Widget>[
      Expanded(
        child: OutlinedButton(
          onPressed: () {
            Haptics.tap();
            onNo();
          },
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52.0)),
          child: const Text('No'),
        ),
      ),
      const SizedBox(width: 10.0),
      Expanded(
        child: FilledButton(
          onPressed: () {
            Haptics.success();
            onYes();
          },
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52.0)),
          child: const Text('Yes, right'),
        ),
      ),
    ],
  );
}

class _TextAction extends StatelessWidget {
  const _TextAction({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Center(
      child: PressScale(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(vertical: 10.0, horizontal: 12.0),
          child: Text(
            label,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontSize: 15.0,
              fontWeight: FontWeight.w600,
              decoration: TextDecoration.underline,
              decorationColor: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// The Cal loader with a line under it, in the card's place.
class _Waiting extends StatelessWidget {
  const _Waiting({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return _Panel(
      children: <Widget>[
        const SizedBox(height: 10.0),
        const Center(child: CalLoader()),
        const SizedBox(height: 12.0),
        Text(
          label,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(fontSize: 14.5, color: theme.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 6.0),
      ],
    );
  }
}
