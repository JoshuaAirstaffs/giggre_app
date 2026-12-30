import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:giggre_app/core/theme/app_colors.dart';

import 'vehicle_info.dart';

/// Add or edit the worker's delivery vehicle. Saving always sends it back to
/// 'pending' for admin review. Pops true once saved.
class VehicleInfoScreen extends StatefulWidget {
  const VehicleInfoScreen({super.key});

  static Future<bool> push(BuildContext context) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const VehicleInfoScreen()),
    );
    return saved == true;
  }

  @override
  State<VehicleInfoScreen> createState() => _VehicleInfoScreenState();
}

class _VehicleInfoScreenState extends State<VehicleInfoScreen> {
  final _formKey = GlobalKey<FormState>();
  final _plateCtrl = TextEditingController();
  final _makeCtrl = TextEditingController();
  final _colorCtrl = TextEditingController();

  VehicleType _type = VehicleType.motorcycle;
  VehicleInfo? _current;

  // The four vehicle shots (kVehicleSides): a newly picked file wins over
  // the saved URL.
  final Map<String, File> _sideFiles = {};
  final Map<String, String> _sideUrls = {};
  final Map<String, String> _sidePaths = {};

  // Motor vehicles only. Each can be a new photo or one already in My
  // Documents.
  final _license = _DocSlot(kDriversLicenseCategory, 'drivers_license');
  final _orcr = _DocSlot(kVehicleOrcrCategory, 'or_cr');

  // Not the registered owner → a signed authorization letter is required
  // too. OR/CR and the letter then share a tabbed card (_docTab: 0 / 1).
  bool _ownsVehicle = true;
  final _authLetter =
      _DocSlot(kVehicleAuthLetterCategory, 'authorization_letter');
  int _docTab = 0;

  bool _loading = true;
  bool _saving = false;
  bool _showPhotoErrors = false;

  String get _uid => FirebaseAuth.instance.currentUser?.uid ?? '';

  CollectionReference<Map<String, dynamic>> get _docsRef =>
      FirebaseFirestore.instance
          .collection('users')
          .doc(_uid)
          .collection('documents');

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _plateCtrl.dispose();
    _makeCtrl.dispose();
    _colorCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final user =
          await FirebaseFirestore.instance.collection('users').doc(_uid).get();
      final v = VehicleInfo.fromUser(user.data());
      if (v != null) {
        _current = v;
        _type = v.type;
        _plateCtrl.text = v.plate;
        _makeCtrl.text = v.makeModel;
        _colorCtrl.text = v.color;
        _sideUrls.addAll(v.photos);
        _sidePaths.addAll(v.photoPaths);
        _license.setSaved(v.licenseUrl, v.licensePath);
        _orcr.setSaved(v.orcrUrl, v.orcrPath);
        _ownsVehicle = v.ownsVehicle;
        _authLetter.setSaved(v.authLetterUrl, v.authLetterPath);
      }
      // Reuse a licence / OR-CR already filed under its own category.
      for (final slot in [_license, _orcr, _authLetter]) {
        if (slot.has) continue;
        final docs = await _docsRef
            .where('category', isEqualTo: slot.category)
            .limit(1)
            .get();
        if (docs.docs.isNotEmpty) {
          final d = docs.docs.first.data();
          slot.setSaved((d['url'] as String?) ?? '',
              (d['storagePath'] as String?) ?? '');
        }
      }
    } catch (_) {
      // Start from an empty form.
    }
    if (mounted) setState(() => _loading = false);
  }

  /// Camera / gallery / (optionally) My Documents. Returns a new file, or a
  /// document already uploaded, or null when cancelled.
  Future<Object?> _pick({bool fromDocuments = false}) async {
    final choice = await showModalBottomSheet<Object>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Take a photo'),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choose from gallery'),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
            if (fromDocuments)
              ListTile(
                leading: const Icon(Icons.folder_open_rounded),
                title: const Text('Choose from My Documents'),
                onTap: () => Navigator.pop(ctx, 'documents'),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (choice == 'documents') return _pickFromDocuments();
    if (choice is! ImageSource) return null;
    final picked = await ImagePicker().pickImage(
      source: choice,
      imageQuality: 80,
      maxWidth: 1800,
    );
    return picked == null ? null : File(picked.path);
  }

  Future<_SavedDoc?> _pickFromDocuments() async {
    List<_SavedDoc> docs;
    try {
      final snap = await _docsRef.get();
      docs = [
        for (final d in snap.docs)
          if (_isImageName((d.data()['name'] as String?) ?? '') &&
              ((d.data()['url'] as String?) ?? '').isNotEmpty)
            _SavedDoc(
              url: d.data()['url'] as String,
              path: (d.data()['storagePath'] as String?) ?? '',
              name: (d.data()['name'] as String?) ?? '',
              category: (d.data()['category'] as String?) ?? '',
            ),
      ];
    } catch (_) {
      _snack('Couldn\'t load your documents. Please try again.');
      return null;
    }
    if (!mounted) return null;
    if (docs.isEmpty) {
      _snack('No photos in My Documents yet.');
      return null;
    }
    return showModalBottomSheet<_SavedDoc>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => _DocumentPickerSheet(docs: docs),
    );
  }

  static bool _isImageName(String name) =>
      RegExp(r'\.(jpe?g|png|heic|heif|webp)$', caseSensitive: false)
          .hasMatch(name);

  Future<void> _pickInto(_DocSlot slot) async {
    final r = await _pick(fromDocuments: true);
    if (!mounted || r == null) return;
    setState(() {
      if (r is File) slot.pickFile(r);
      if (r is _SavedDoc) slot.setSaved(r.url, r.path);
    });
  }

  bool _hasSide(String side) =>
      _sideFiles[side] != null || (_sideUrls[side] ?? '').isNotEmpty;
  bool get _hasPhoto => kVehicleSides.every(_hasSide);

  Future<void> _save() async {
    setState(() => _showPhotoErrors = true);
    final fieldsOk = _formKey.currentState?.validate() ?? false;
    final docsOk = !_type.isMotor ||
        (_license.has && _orcr.has && (_ownsVehicle || _authLetter.has));
    final photosOk = _hasPhoto && docsOk;
    // Show the tab that's missing its document.
    if (_type.isMotor && !_ownsVehicle) {
      if (!_orcr.has) {
        _docTab = 0;
      } else if (!_authLetter.has) {
        _docTab = 1;
      }
    }
    if (!fieldsOk || !photosOk) {
      _snack(photosOk
          ? 'Please fill in the missing details.'
          : 'Please add the required photos.');
      return;
    }

    setState(() => _saving = true);
    try {
      final storage = FirebaseStorage.instance;
      final ts = DateTime.now().millisecondsSinceEpoch;

      for (final side in kVehicleSides) {
        final file = _sideFiles[side];
        if (file == null) continue;
        final path = 'users/$_uid/profile/vehicle_${side}_$ts.jpg';
        final ref = storage.ref(path);
        await ref.putFile(file, SettableMetadata(contentType: 'image/jpeg'));
        final old = _sidePaths[side] ?? '';
        _sideUrls[side] = await ref.getDownloadURL();
        _sidePaths[side] = path;
        _sideFiles.remove(side);
        if (old.isNotEmpty && old != path) {
          storage.ref(old).delete().ignore();
        }
      }

      if (_type.isMotor) {
        for (final slot in [
          _license,
          _orcr,
          if (!_ownsVehicle) _authLetter,
        ]) {
          final file = slot.file;
          if (file == null) continue;
          final name = '${slot.filePrefix}_$ts.jpg';
          final path = 'users/$_uid/documents/${slot.category}/$name';
          final ref = storage.ref(path);
          await ref.putFile(file, SettableMetadata(contentType: 'image/jpeg'));
          final url = await ref.getDownloadURL();
          // List it in My Documents too.
          await _docsRef.add({
            'category': slot.category,
            'name': name,
            'url': url,
            'storagePath': path,
            'fileSize': await file.length(),
            'uploadedAt': FieldValue.serverTimestamp(),
          });
          slot.setSaved(url, path);
        }
      }

      await FirebaseFirestore.instance.collection('users').doc(_uid).update({
        kVehicleField: {
          'type': _type.id,
          'plate': _type.isMotor ? _normalizePlate(_plateCtrl.text) : '',
          'makeModel': _makeCtrl.text.trim(),
          'color': _colorCtrl.text.trim(),
          'photos': {
            for (final side in kVehicleSides)
              side: {'url': _sideUrls[side], 'path': _sidePaths[side] ?? ''},
          },
          'photoUrl': _sideUrls['front'],
          'photoPath': _sidePaths['front'] ?? '',
          'licenseUrl': _type.isMotor ? _license.url : '',
          'licensePath': _type.isMotor ? _license.path : '',
          'orcrUrl': _type.isMotor ? _orcr.url : '',
          'orcrPath': _type.isMotor ? _orcr.path : '',
          'ownsVehicle': !_type.isMotor || _ownsVehicle,
          'authLetterUrl':
              _type.isMotor && !_ownsVehicle ? _authLetter.url : '',
          'authLetterPath':
              _type.isMotor && !_ownsVehicle ? _authLetter.path : '',
          'status': 'pending',
          'remarks': '',
          'updatedAt': FieldValue.serverTimestamp(),
        },
      });

      if (!mounted) return;
      await _showSavedDialog();
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        _snack('Couldn\'t save your vehicle. Please try again.');
      }
    }
  }

  Future<void> _showSavedDialog() {
    const green = Color(0xFF16A34A);
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        final onSurface = Theme.of(ctx).colorScheme.onSurface;
        return AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          contentPadding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: green.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.check_rounded, color: green, size: 36),
              ),
              const SizedBox(height: 16),
              const Text(
                'Vehicle Submitted',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                'We\'ll review your vehicle details shortly. You can still '
                'take delivery gigs while it\'s being reviewed.',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.4,
                  color: onSurface.withValues(alpha: 0.65),
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: kBlue,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text(
                    'Done',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  static String _normalizePlate(String s) =>
      s.trim().toUpperCase().replaceAll(RegExp(r'\s+'), ' ');

  void _snack(String msg) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(msg)));

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final onSurface = theme.colorScheme.onSurface;
    final bg = theme.scaffoldBackgroundColor;

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        elevation: 0,
        title: Text(
          'My Vehicle',
          style: TextStyle(
              color: onSurface, fontSize: 17, fontWeight: FontWeight.w700),
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(
              height: 1, color: isDark ? kBorder : const Color(0xFFE2E8F0)),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Form(
              key: _formKey,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
                children: [
                  if (_current != null) _StatusBanner(vehicle: _current!),
                  Text(
                    'Hosts see your vehicle type, plate, colour and photo so '
                    'they know who to hand their items to. Your driver\'s '
                    'licence and vehicle documents stay private and are only seen by Giggre for '
                    'review.',
                    style: TextStyle(
                        color: onSurface.withValues(alpha: 0.7),
                        fontSize: 13,
                        height: 1.4),
                  ),
                  const SizedBox(height: 20),
                  _label('Vehicle type', onSurface),
                  SegmentedButton<VehicleType>(
                    showSelectedIcon: false,
                    segments: [
                      for (final t in VehicleType.values)
                        ButtonSegment(
                          value: t,
                          icon: Icon(t.icon, size: 18),
                          label: Text(t.label),
                        ),
                    ],
                    selected: {_type},
                    onSelectionChanged: _saving
                        ? null
                        : (s) => setState(() => _type = s.first),
                  ),
                  const SizedBox(height: 20),
                  if (_type.isMotor) ...[
                    _label('Plate number', onSurface),
                    _field(
                      _plateCtrl,
                      hint: 'e.g. ABC 1234',
                      caps: TextCapitalization.characters,
                      validator: (v) => (v ?? '').trim().length < 2
                          ? 'Enter your plate number'
                          : null,
                    ),
                    const SizedBox(height: 16),
                  ],
                  _label('Make and model', onSurface),
                  _field(
                    _makeCtrl,
                    hint: _type == VehicleType.bicycle
                        ? 'e.g. Trinx mountain bike'
                        : _type == VehicleType.car
                            ? 'e.g. Toyota Vios'
                            : 'e.g. Honda Click 125i',
                    caps: TextCapitalization.words,
                    validator: (v) => (v ?? '').trim().isEmpty
                        ? 'Enter the make and model'
                        : null,
                  ),
                  const SizedBox(height: 16),
                  _label('Colour', onSurface),
                  _field(
                    _colorCtrl,
                    hint: 'e.g. Red and black',
                    caps: TextCapitalization.sentences,
                    validator: (v) =>
                        (v ?? '').trim().isEmpty ? 'Enter the colour' : null,
                  ),
                  const SizedBox(height: 24),
                  _label('Vehicle photos', onSurface),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      _type.isMotor
                          ? 'Take all four sides. Make sure the plate shows in '
                              'the front or back shot.'
                          : 'Take all four sides of your bicycle.',
                      style: TextStyle(
                          color: onSurface.withValues(alpha: 0.6),
                          fontSize: 12),
                    ),
                  ),
                  GridView.count(
                    crossAxisCount: 2,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: 1.25,
                    children: [
                      for (final side in kVehicleSides)
                        _PhotoTile(
                          file: _sideFiles[side],
                          url: _sideUrls[side] ?? '',
                          placeholder: kVehicleSideLabels[side]!,
                          caption: kVehicleSideLabels[side],
                          icon: _type.icon,
                          compact: true,
                          error: _showPhotoErrors && !_hasSide(side),
                          onTap: _saving
                              ? null
                              : () async {
                                  final f = await _pick();
                                  if (f is File) {
                                    setState(() => _sideFiles[side] = f);
                                  }
                                },
                        ),
                    ],
                  ),
                  if (_type.isMotor) ...[
                    const SizedBox(height: 20),
                    _label('Driver\'s licence', onSurface),
                    _PhotoTile(
                      file: _license.file,
                      url: _license.url,
                      placeholder: 'Add a photo of the front of your licence',
                      icon: Icons.badge_outlined,
                      error: _showPhotoErrors && !_license.has,
                      onTap: _saving ? null : () => _pickInto(_license),
                    ),
                    const SizedBox(height: 20),
                    _label('Who owns this vehicle?', onSurface),
                    SegmentedButton<bool>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: true, label: Text('I own it')),
                        ButtonSegment(
                            value: false, label: Text('Someone else')),
                      ],
                      selected: {_ownsVehicle},
                      onSelectionChanged: _saving
                          ? null
                          : (v) => setState(() {
                                _ownsVehicle = v.first;
                                _docTab = 0;
                              }),
                    ),
                    const SizedBox(height: 16),
                    if (_ownsVehicle) ...[
                      _label('OR/CR', onSurface),
                      _hint(_kOrcrHint, onSurface),
                      _orcrTile(),
                    ] else
                      _docTabs(isDark, onSurface),
                  ],
                  const SizedBox(height: 28),
                  SizedBox(
                    height: 50,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: kBlue,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: _saving ? null : _save,
                      child: _saving
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white),
                            )
                          : Text(
                              _current == null
                                  ? 'Save vehicle'
                                  : 'Save changes',
                              style: const TextStyle(
                                  fontSize: 15, fontWeight: FontWeight.w700),
                            ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }

  static const _kOrcrHint =
      'Official Receipt and Certificate of Registration of this vehicle.';
  static const _kAuthHint =
      'A signed letter from the registered owner allowing you to use this '
      'vehicle for deliveries. Include a copy of their valid ID in the photo.';

  Widget _hint(String text, Color onSurface) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          text,
          style: TextStyle(
              color: onSurface.withValues(alpha: 0.6),
              fontSize: 12,
              height: 1.35),
        ),
      );

  Widget _orcrTile() => _PhotoTile(
        file: _orcr.file,
        url: _orcr.url,
        placeholder: 'Add a photo of the OR/CR',
        icon: Icons.receipt_long_outlined,
        error: _showPhotoErrors && !_orcr.has,
        onTap: _saving ? null : () => _pickInto(_orcr),
      );

  // OR/CR and Authorization letter, side by side as tabs, when the worker
  // isn't the registered owner. A red dot marks a tab still missing its
  // photo after a save attempt; a check marks one that's done.
  Widget _docTabs(bool isDark, Color onSurface) {
    final tabs = [
      ('OR/CR', _orcr),
      ('Authorization letter', _authLetter),
    ];
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: kSub.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              for (var i = 0; i < tabs.length; i++)
                Expanded(
                  child: InkWell(
                    onTap: () => setState(() => _docTab = i),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: _docTab == i
                                ? kBlue
                                : kSub.withValues(alpha: 0.2),
                            width: _docTab == i ? 2 : 1,
                          ),
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Flexible(
                            child: Text(
                              tabs[i].$1,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: _docTab == i
                                    ? onSurface
                                    : onSurface.withValues(alpha: 0.55),
                                fontSize: 13,
                                fontWeight: _docTab == i
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          if (tabs[i].$2.has)
                            const Icon(Icons.check_circle_rounded,
                                size: 14, color: Color(0xFF16A34A))
                          else if (_showPhotoErrors)
                            Container(
                              width: 7,
                              height: 7,
                              decoration: const BoxDecoration(
                                color: Color(0xFFEF4444),
                                shape: BoxShape.circle,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: _docTab == 0
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [_hint(_kOrcrHint, onSurface), _orcrTile()],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _hint(_kAuthHint, onSurface),
                      _PhotoTile(
                        file: _authLetter.file,
                        url: _authLetter.url,
                        placeholder: 'Add a photo of the signed letter',
                        icon: Icons.history_edu_outlined,
                        error: _showPhotoErrors && !_authLetter.has,
                        onTap: _saving
                            ? null
                            : () => _pickInto(_authLetter),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _label(String text, Color onSurface) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          text,
          style: TextStyle(
              color: onSurface, fontSize: 13.5, fontWeight: FontWeight.w600),
        ),
      );

  Widget _field(
    TextEditingController c, {
    required String hint,
    TextCapitalization caps = TextCapitalization.none,
    String? Function(String?)? validator,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    OutlineInputBorder border(Color color) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: color),
        );
    return TextFormField(
      controller: c,
      enabled: !_saving,
      textCapitalization: caps,
      style: TextStyle(
          color: Theme.of(context).colorScheme.onSurface, fontSize: 14),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(color: kSub, fontSize: 13),
        filled: true,
        fillColor: isDark ? kCard : const Color(0xFFF8FAFC),
        border: border(kSub.withValues(alpha: 0.2)),
        enabledBorder: border(kSub.withValues(alpha: 0.2)),
        focusedBorder: border(kBlue),
        errorBorder: border(Colors.redAccent.withValues(alpha: 0.6)),
        focusedErrorBorder: border(Colors.redAccent),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      ),
      validator: validator,
    );
  }
}

class _StatusBanner extends StatelessWidget {
  final VehicleInfo vehicle;
  const _StatusBanner({required this.vehicle});

  @override
  Widget build(BuildContext context) {
    final (color, icon, text) = switch (vehicle.status) {
      VehicleStatus.approved => (
          const Color(0xFF16A34A),
          Icons.verified_rounded,
          'Approved. Editing sends it back for review, but you can keep '
              'taking delivery gigs meanwhile.',
        ),
      VehicleStatus.pending => (
          const Color(0xFFD97706),
          Icons.schedule_rounded,
          'In review. You can already take delivery gigs.',
        ),
      VehicleStatus.rejected => (
          Colors.redAccent,
          Icons.error_outline_rounded,
          'Not approved${vehicle.remarks.isNotEmpty ? ': ${vehicle.remarks}' : ''}. '
              'Update your details to take delivery gigs again.',
        ),
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontSize: 13,
                  height: 1.35),
            ),
          ),
        ],
      ),
    );
  }
}

class _PhotoTile extends StatelessWidget {
  final File? file;
  final String url;
  final String placeholder;
  final IconData icon;
  final bool error;
  final VoidCallback? onTap;

  /// Grid cell: fills its slot instead of a fixed height.
  final bool compact;

  /// Label pinned on the photo once one is picked (e.g. "Front").
  final String? caption;

  const _PhotoTile({
    this.compact = false,
    this.caption,
    required this.file,
    required this.url,
    required this.placeholder,
    required this.icon,
    required this.error,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasImage = file != null || url.isNotEmpty;
    final borderColor =
        error ? Colors.redAccent : kSub.withValues(alpha: 0.25);
    final Widget image = file != null
        ? Image.file(file!, fit: BoxFit.cover)
        : CachedNetworkImage(imageUrl: url, fit: BoxFit.cover);

    return Material(
      color: isDark ? kCard : const Color(0xFFF8FAFC),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: compact ? null : (hasImage ? 180 : 110),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: borderColor),
          ),
          child: hasImage
              ? Stack(
                  fit: StackFit.expand,
                  children: [
                    image,
                    if (caption != null)
                      Positioned(
                        left: 6,
                        top: 6,
                        child: _chip(caption!),
                      ),
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: compact
                          ? Container(
                              padding: const EdgeInsets.all(5),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.6),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(Icons.edit_rounded,
                                  size: 14, color: Colors.white),
                            )
                          : _chip('Replace'),
                    ),
                  ],
                )
              : Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(compact ? Icons.add_a_photo_outlined : icon,
                        size: compact ? 24 : 28,
                        color: error ? Colors.redAccent : kSub),
                    const SizedBox(height: 8),
                    Text(
                      placeholder,
                      style: TextStyle(
                          color: error ? Colors.redAccent : kSub,
                          fontSize: 13),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

Widget _chip(String text) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(text,
          style: const TextStyle(
              color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w600)),
    );

/// One required document photo on the form (licence, OR/CR): either a new
/// file to upload, or a file already in Storage (saved or from My Documents).
class _DocSlot {
  final String category;
  final String filePrefix;
  _DocSlot(this.category, this.filePrefix);

  File? file;
  String url = '';
  String path = '';

  bool get has => file != null || url.isNotEmpty;

  void pickFile(File f) => file = f;

  void setSaved(String u, String p) {
    file = null;
    url = u;
    path = p;
  }
}

class _SavedDoc {
  final String url;
  final String path;
  final String name;
  final String category;
  const _SavedDoc({
    required this.url,
    required this.path,
    required this.name,
    required this.category,
  });
}

const _kCategoryLabels = {
  'worker_valid_id': 'Valid ID',
  kDriversLicenseCategory: 'Driver\'s License',
  kVehicleOrcrCategory: 'Vehicle OR/CR',
  kVehicleAuthLetterCategory: 'Authorization Letter',
  'worker_skill_certificate': 'Skill Certificates',
  'worker_resume': 'Resume / CV',
  'worker_other': 'Other Documents',
};

class _DocumentPickerSheet extends StatelessWidget {
  final List<_SavedDoc> docs;
  const _DocumentPickerSheet({required this.docs});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Text(
                'Choose from My Documents',
                style: TextStyle(
                    color: onSurface,
                    fontSize: 16,
                    fontWeight: FontWeight.w700),
              ),
            ),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                itemCount: docs.length,
                separatorBuilder: (_, _) => const SizedBox(height: 4),
                itemBuilder: (ctx, i) {
                  final d = docs[i];
                  return ListTile(
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                    onTap: () => Navigator.pop(ctx, d),
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: CachedNetworkImage(
                        imageUrl: d.url,
                        width: 56,
                        height: 56,
                        fit: BoxFit.cover,
                        placeholder: (_, _) => Container(
                          width: 56,
                          height: 56,
                          color: onSurface.withValues(alpha: 0.08),
                        ),
                        errorWidget: (_, _, _) => Container(
                          width: 56,
                          height: 56,
                          color: onSurface.withValues(alpha: 0.08),
                          child: Icon(Icons.broken_image_outlined,
                              color: onSurface.withValues(alpha: 0.4)),
                        ),
                      ),
                    ),
                    title: Text(
                      d.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: onSurface,
                          fontSize: 14,
                          fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      _kCategoryLabels[d.category] ?? 'Document',
                      style: TextStyle(
                          color: onSurface.withValues(alpha: 0.6),
                          fontSize: 12.5),
                    ),
                    trailing: Icon(Icons.chevron_right_rounded,
                        color: onSurface.withValues(alpha: 0.4)),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
