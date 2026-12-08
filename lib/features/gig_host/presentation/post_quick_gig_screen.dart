import 'dart:async';
import '../../../core/utils/location_fallback.dart';
import 'package:giggre_app/core/services/unverified_limit.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:giggre_app/core/constants/api_keys.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:latlong2/latlong.dart' as ll;
import 'package:http/http.dart' as http;
import 'package:audioplayers/audioplayers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/services/content_filter_service.dart';
import '../../../core/services/gms_availability.dart';
import '../../../core/widgets/content_rejection_modal.dart';
import '../../../core/utils/country_check.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/map_style.dart';
import '../../../core/providers/current_user_provider.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../../core/utils/gig_route.dart';
import '../../../core/utils/google_geocode.dart';
import '../../../core/utils/gig_area.dart';
import '../../gig_shared/dropoff_point_field.dart';
import '../../gig_shared/delivery_price_suggestion.dart';
import '../../gig_shared/delivery_payment.dart';
import '../../gig_shared/pet_care.dart';
import '../../tutorial/controller/tutorial_controller.dart';
import '../../tutorial/flows/quick_gig_flow.dart';
import '../../tutorial/widgets/tutorial_anchor.dart';
import '../models/gig_template_model.dart';
import '../models/quick_gig_model.dart';
import '../services/quick_gig_matching_service.dart';
import 'widgets/template_name_dialog.dart';
import 'widgets/task_type_picker.dart';
import 'widgets/gig_images_picker.dart';
import '../../../core/services/gig_location_privacy.dart';
import '../../../core/utils/host_display_name.dart';

// ─────────────────────────────────────────────────────────────────────────────
//  Post Quick Gig Screen
// ─────────────────────────────────────────────────────────────────────────────
class PostQuickGigScreen extends StatefulWidget {
  final String hostName;
  final GigTemplateModel? template;
  const PostQuickGigScreen({super.key, required this.hostName, this.template});

  @override
  State<PostQuickGigScreen> createState() => _PostQuickGigScreenState();
}

class _PostQuickGigScreenState extends State<PostQuickGigScreen> {
  final _formKey = GlobalKey<FormState>();
  final _titleCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _budgetCtrl = TextEditingController();

  // Pay type — 'flat' (budget field is the job total) or 'hourly' (budget
  // field is the rate). No estimated-hours input — budget for an hourly
  // gig is just the rate itself; the display sites that know about
  // hourly gigs show it as "$X/hr" rather than treating it as a total.
  String _payType = 'flat';

  // Optional, shown for both flat and hourly gigs — purely informational
  // (a rough time-commitment hint for the worker), never used for pay.
  final _workDurationCtrl = TextEditingController();

  // Multi-worker slots
  int _workerSlots = 1;

  // Schedule
  DateTime? _scheduledDate;
  TimeOfDay? _scheduledTime;

  // Location
  Position? _gpsPosition;
  LatLng? _mapPosition;
  String _address = '';
  String _gpsAddress = '';
  bool _loadingLocation = false;
  String? _locationError;
  bool _useMapLocation = false;

  // GSIN task type (admin catalog) — gives the gig its GSINS/GSKU codes.
  String? _taskTypeId;

  // Drop-off point for delivery / errand task types (see
  // core/utils/gig_route.dart). The normal location becomes the pick-up point.
  GeoPoint? _dropoff;
  String _dropoffAddress = '';
  bool _dropoffFromGps = false;
  // Who pays the worker on a delivery (gig_shared/delivery_payment.dart).
  DeliveryPayer _payer = DeliveryPayer.host;
  final _receiverNameCtrl = TextEditingController();
  final _receiverPhoneCtrl = TextEditingController();
  bool _receiverNameError = false;
  bool _locatingDropoff = false;
  bool _dropoffError = false;

  bool get _isRouteGig => RouteGigRules.instance.isRouteTaskType(_taskTypeId);

  // Pet care (gig_shared/pet_care.dart).

  bool get _isPetGig =>

      PetCareRules.instance.isPetTaskType(_taskTypeId);

  PetInfo _pet = const PetInfo();

  bool _petTouched = false; // host changed the pet section

  bool _petError = false;

  final _petNotesCtrl = TextEditingController();

  // Until the host touches it, the pet type follows the skill (Dog Walking → Dog).

  PetInfo get _petEffective {

    if (_petTouched || _pet.types.isNotEmpty) return _pet;

    final t = PetCareRules.instance.defaultTypeFor(taskTypeId: _taskTypeId);

    return t == null ? _pet : _pet.copyWith(types: {t});

  }
  // Typed under "Other" (task type not in the GSIN Library).
  String _customTaskType = '';

  // Currency of the gig's location, so the ₱/$ shown while filling the form
  // matches what the gig is saved with. Looked up per source (GPS / map pin);
  // until a lookup lands, the host's profile currency is shown.
  String? _gpsCurrency;
  String? _mapCurrency;
  int _mapCurrencyLookup = 0;

  String get _gigCurrency =>
      (_useMapLocation ? _mapCurrency : _gpsCurrency) ??
      context.read<CurrentUserProvider>().currencyCode;

  // For build(): rebuilds when the profile currency (the fallback) changes.
  String _watchGigCurrency() {
    context.watch<CurrentUserProvider>();
    return _gigCurrency;
  }

  Future<void> _lookupGpsCurrency(double lat, double lng) async {
    final country = await countryCodeFromCoordinates(lat, lng);
    if (!mounted || country == null) return;
    setState(() => _gpsCurrency = CurrencyFormatter.countryToCurrency(country));
  }

  Future<void> _lookupMapCurrency(double lat, double lng) async {
    final lookup = ++_mapCurrencyLookup;
    final country = await countryCodeFromCoordinates(lat, lng);
    if (!mounted || lookup != _mapCurrencyLookup || country == null) return;
    setState(() => _mapCurrency = CurrencyFormatter.countryToCurrency(country));
  }

  // Gig photos (optional, up to 5) — uploaded when the gig is posted.
  final _imagesCtrl = GigImagesController();
  bool _posting = false;
  final _errorPlayer = AudioPlayer();

  @override
  void initState() {
    super.initState();
    RouteGigRules.instance.ensureLoaded().then((_) {
      if (mounted) setState(() {});
    });
    PetCareRules.instance.ensureLoaded().then((_) {
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => context.read<TutorialController>().startIfNeeded(quickGigFlow),
    );
    _fetchGpsLocation();
    // Recompute the "Total: ..." hint under the worker-slots stepper live.
    _budgetCtrl.addListener(() {
      if (mounted && _workerSlots > 1) setState(() {});
    });
    final t = widget.template;
    if (t != null) {
      _titleCtrl.text = t.title;
      _descCtrl.text = t.description;
      _payType = t.payType;
      // Same on-screen field either way — its label just flips between
      // "Amount" and "Hourly Rate" depending on _payType above.
      final amount = t.payType == 'hourly' ? t.hourlyRate : t.budget;
      if (amount != null && amount > 0) {
        _budgetCtrl.text = amount.toStringAsFixed(0);
      }
      if (t.workDurationHours != null) {
        _workDurationCtrl.text = t.workDurationHours!.toStringAsFixed(
          t.workDurationHours! == t.workDurationHours!.roundToDouble() ? 0 : 1,
        );
      }
      _workerSlots = t.workerSlots.clamp(1, 50);
      // Deliberately not carrying over scheduledDate/scheduledTime — a
      // reposted gig always starts with a blank schedule so the host picks
      // a fresh one.
    }
  }

  @override
  void dispose() {
    _receiverNameCtrl.dispose();
    _receiverPhoneCtrl.dispose();
    _petNotesCtrl.dispose();
    _imagesCtrl.dispose();
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _budgetCtrl.dispose();
    _workDurationCtrl.dispose();
    _errorPlayer.dispose();
    super.dispose();
  }

  // ── GPS ─────────────────────────────────────────────────────────────────────
  Future<void> _fetchGpsLocation() async {
    setState(() {
      _loadingLocation = true;
      _locationError = null;
    });
    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        setState(() {
          _locationError = 'Location services disabled. Please enable GPS.';
          _loadingLocation = false;
        });
        return;
      }

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        setState(() {
          _locationError = 'Location permission denied. Tap to retry.';
          _loadingLocation = false;
        });
        return;
      }

      Position? pos = await Geolocator.getLastKnownPosition();
      pos ??= await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 15),
        ),
      );

      // Save position immediately — geocoding failure won't block submission
      if (!mounted) return;
      setState(() {
        _gpsPosition = pos;
        _loadingLocation = false;
      });
      _lookupGpsCurrency(pos.latitude, pos.longitude);

      // Geocoding is best-effort: Google first (core/utils/google_geocode.dart),
      // then Nominatim below if Google fails.
      final g = await googleReverseGeocode(pos.latitude, pos.longitude);
      if (g != null && g.address.isNotEmpty) {
        if (!mounted) return;
        setState(() {
          _gpsAddress = g.address;
          if (!_useMapLocation) _address = g.address;
        });
        return;
      }
      try {
        final uri = Uri.parse(
          'https://nominatim.openstreetmap.org/reverse'
          '?lat=${pos.latitude}&lon=${pos.longitude}&format=json',
        );
        final res = await http
            .get(uri, headers: {'User-Agent': 'giggre_app/1.0'})
            .timeout(const Duration(seconds: 10));
        String address = 'GPS location ready';
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body) as Map<String, dynamic>;
          final addrObj = data['address'] as Map<String, dynamic>?;
          final placeName = data['name'] as String?;
          final displayName = data['display_name'] as String?;
          final parts = [
            if (placeName != null && placeName.isNotEmpty) placeName,
            if (addrObj != null) ...[
              addrObj['road'] ?? addrObj['pedestrian'] ?? addrObj['footway'],
              addrObj['suburb'] ?? addrObj['neighbourhood'],
              addrObj['city'] ?? addrObj['town'] ?? addrObj['village'],
              addrObj['state'],
            ],
          ].whereType<String>().where((s) => s.isNotEmpty).toList();
          if (parts.isNotEmpty) {
            address = parts.join(', ');
          } else if (displayName != null && displayName.isNotEmpty) {
            address = displayName;
          }
        }
        if (mounted) {
          setState(() {
            _gpsAddress = address;
            if (!_useMapLocation) _address = address;
          });
        }
      } catch (_) {
        if (mounted) {
          setState(() {
            _gpsAddress = 'GPS location ready';
            if (!_useMapLocation) _address = 'GPS location ready';
          });
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _locationError = 'Could not get location. Tap to retry.';
        _loadingLocation = false;
      });
    }
  }

  // ── Schedule pickers ─────────────────────────────────────────────────────────
  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _scheduledDate ?? now,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
      builder: (ctx, child) => Theme(
        data: Theme.of(ctx).copyWith(
          colorScheme: Theme.of(
            ctx,
          ).colorScheme.copyWith(primary: kAmber, onPrimary: Colors.black),
        ),
        child: child!,
      ),
    );
    if (picked != null) setState(() => _scheduledDate = picked);
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _scheduledTime ?? TimeOfDay.now(),
      builder: (ctx, child) => Theme(
        data: Theme.of(ctx).copyWith(
          colorScheme: Theme.of(
            ctx,
          ).colorScheme.copyWith(primary: kAmber, onPrimary: Colors.black),
        ),
        child: child!,
      ),
    );
    if (picked != null) setState(() => _scheduledTime = picked);
  }

  // ── Map location picker ───────────────────────────────────────────────────────
  Future<void> _openMapPicker() async {
    final initial =
        _mapPosition ??
        (_gpsPosition != null
            ? LatLng(_gpsPosition!.latitude, _gpsPosition!.longitude)
            : null);

    final result = await Navigator.push<_PickedLocation>(
      context,
      MaterialPageRoute(
        builder: (_) => _MapPickerScreen(initialPosition: initial),
      ),
    );

    if (result != null) {
      setState(() {
        _mapPosition = result.position;
        _address = result.address;
        _useMapLocation = true;
        _locationError = null;
        _mapCurrency = null;
      });
      _lookupMapCurrency(result.position.latitude, result.position.longitude);
    }
  }

  // ── Drop-off picker (delivery / errand task types) ─────────────────────────
  LatLng? get _pickupLatLng => _useMapLocation
      ? _mapPosition
      : (_gpsPosition != null
            ? LatLng(_gpsPosition!.latitude, _gpsPosition!.longitude)
            : null);

  Future<void> _openDropoffPicker() async {
    final initial = _dropoff != null
        ? LatLng(_dropoff!.latitude, _dropoff!.longitude)
        : _pickupLatLng;
    final result = await Navigator.push<_PickedLocation>(
      context,
      MaterialPageRoute(
        builder: (_) => _MapPickerScreen(initialPosition: initial),
      ),
    );
    if (result != null && mounted) {
      setState(() {
        _dropoff = GeoPoint(result.position.latitude, result.position.longitude);
        _dropoffAddress = result.address;
        _dropoffFromGps = false;
        _dropoffError = false;
      });
    }
  }

  Future<void> _useMyLocationForDropoff() async {
    setState(() => _locatingDropoff = true);
    final here = await locateDropoffHere(context);
    if (!mounted) return;
    setState(() {
      _locatingDropoff = false;
      if (here != null) {
        _dropoff = here.point;
        _dropoffAddress = here.address;
        _dropoffFromGps = true;
        _dropoffError = false;
      }
    });
  }

  double? get _dropoffDistanceKm {
    final p = _pickupLatLng;
    if (p == null || _dropoff == null) return null;
    return routeDistanceKm(GeoPoint(p.latitude, p.longitude), _dropoff!);
  }

  Widget _buildPetSection() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const SizedBox(height: 20),
      _SectionLabel('About the pet(s)'),
      const SizedBox(height: 12),
      PetInfoField(
        accent: kGold,
        info: _petEffective,
        onChanged: (v) => setState(() {
          _pet = v;
          _petTouched = true;
          _petError = false;
        }),
        notesController: _petNotesCtrl,
        showError: _petError,
      ),
    ],
  );

  Widget _buildDropoffSection() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const SizedBox(height: 20),
      _SectionLabel('Drop-off point', required: true),
      const SizedBox(height: 10),
      DropoffPointField(
        address: _dropoffAddress,
        hasPoint: _dropoff != null,
        distanceKm: _dropoffDistanceKm,
        showError: _dropoffError,
        onPick: _openDropoffPicker,
        onUseMyLocation: _useMyLocationForDropoff,
        fromGps: _dropoffFromGps,
        locating: _locatingDropoff,
      ),
      // Suggested pay from the road distance — fixed pay only. "Use" fills
      // the Amount field above; the host can still type their own.
      if (_payType != 'hourly')
        DeliveryPriceSuggestion(
          pickupLat: _pickupLatLng?.latitude,
          pickupLng: _pickupLatLng?.longitude,
          dropoffLat: _dropoff?.latitude,
          dropoffLng: _dropoff?.longitude,
          currency: _gigCurrency,
          amountController: _budgetCtrl,
          onUse: (amount) => setState(() {
            _budgetCtrl.text = amount == amount.roundToDouble()
                ? amount.toStringAsFixed(0)
                : amount.toStringAsFixed(2);
          }),
        ),
      const SizedBox(height: 20),
      _SectionLabel('Who pays the worker?', required: true),
      const SizedBox(height: 10),
      DeliveryPayerField(
        accent: kGold,
        payer: _payer,
        onChanged: (v) => setState(() {
          _payer = v;
          _receiverNameError = false;
        }),
        nameController: _receiverNameCtrl,
        phoneController: _receiverPhoneCtrl,
        showNameError: _receiverNameError,
      ),
    ],
  );

  // ── Submit ───────────────────────────────────────────────────────────────────
  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) {
      _showSnack(
        'Some required fields (*) are missing or invalid. Check the fields marked in red.',
        isError: true,
      );
      return;
    }
    if (!await guardUnverifiedLimit(
      context,
      amount: (double.tryParse(_budgetCtrl.text.trim()) ?? 0) * _workerSlots,
      currencyCode: _gigCurrency,
      action: LimitAction.post,
    )) {
      return;
    }
    if (!mounted) return;

    if (ContentFilterService.instance.check(_titleCtrl.text) ||
        ContentFilterService.instance.check(_descCtrl.text)) {
      showContentRejectionModal(context);
      return;
    }

    final hasLocation = _useMapLocation
        ? _mapPosition != null
        : _gpsPosition != null;
    if (!hasLocation) {
      _showSnack(
        _isRouteGig
            ? 'Add the pick-up point: turn on GPS or pick a spot on the map.'
            : 'Add the gig location: turn on GPS or pick a spot on the map.',
        isError: true,
      );
      return;
    }
    if (_isRouteGig && _dropoff == null) {
      setState(() => _dropoffError = true);
      _showSnack('Choose the drop-off point for this delivery.', isError: true);
      return;
    }
    if (_isRouteGig &&
        _payer == DeliveryPayer.receiver &&
        _receiverNameCtrl.text.trim().isEmpty) {
      setState(() => _receiverNameError = true);
      _showSnack("Add the name of the person receiving the delivery.", isError: true);
      return;
    }
    if (_isPetGig && !_petEffective.isComplete) {
      setState(() => _petError = true);
      _showSnack('Pick the pet type, so workers know what to expect.', isError: true);
      return;
    }

    if (_scheduledDate == null) {
      _showSnack(
        'Pick a date and time for the gig.',
        isError: true,
      );
      return;
    }

    if (_scheduledDate != null) {
      final t = _scheduledTime ?? const TimeOfDay(hour: 8, minute: 0);
      final scheduledCheck = DateTime(
        _scheduledDate!.year,
        _scheduledDate!.month,
        _scheduledDate!.day,
        t.hour,
        t.minute,
      );
      if (scheduledCheck.isBefore(DateTime.now())) {
        _showSnack(
          'That time has already passed. Pick a later time or another day.',
          isError: true,
        );
        return;
      }
    }

    // Fallback if gig-location geocoding fails during submit.
    final fallbackCurrency = _gigCurrency;

    setState(() => _posting = true);
    try {
      if (_useMapLocation && _mapPosition != null && _gpsPosition != null) {
        final outside = await isDifferentCountry(
          lat: _mapPosition!.latitude,
          lng: _mapPosition!.longitude,
          otherLat: _gpsPosition!.latitude,
          otherLng: _gpsPosition!.longitude,
        );
        if (outside) {
          if (!mounted) return;
          setState(() => _posting = false);
          _showCountryMismatchDialog();
          return;
        }
      }

      final uid = FirebaseAuth.instance.currentUser!.uid;

      final GeoPoint geoPoint = _useMapLocation && _mapPosition != null
          ? GeoPoint(_mapPosition!.latitude, _mapPosition!.longitude)
          : GeoPoint(_gpsPosition!.latitude, _gpsPosition!.longitude);

      // One lookup gives both the currency's country and the place parts
      // workers can search by (country, region, city, ZIP).
      final place = await placeFromCoordinates(
        geoPoint.latitude,
        geoPoint.longitude,
      );
      // Drop-off's city / province too, so cards can name the area even if
      // the street lookup failed (see gig_route.dart).
      final dropPlace = _isRouteGig && _dropoff != null
          ? await placeFromCoordinates(_dropoff!.latitude, _dropoff!.longitude)
          : null;
      final gigCountry = place?.countryCode;
      final currency = gigCountry != null
          ? CurrencyFormatter.countryToCurrency(gigCountry)
          : fallbackCurrency;

      DateTime? scheduledAt;
      if (_scheduledDate != null) {
        final t = _scheduledTime ?? const TimeOfDay(hour: 8, minute: 0);
        scheduledAt = DateTime(
          _scheduledDate!.year,
          _scheduledDate!.month,
          _scheduledDate!.day,
          t.hour,
          t.minute,
        );
      }

      final rate = double.parse(_budgetCtrl.text.trim());
      final isHourly = _payType == 'hourly';
      // No estimated-hours input — budget for an hourly gig is just the
      // rate itself; the real payout is computed later from actual
      // tracked work duration, not from any hours guessed at posting time.
      final budget = rate;
      final workDurationHours = double.tryParse(_workDurationCtrl.text.trim());
      // Business Name when the host set one, else their full name.
      final hostName =
          await fetchHostDisplayName(uid, fallback: widget.hostName);
      final gig = QuickGigModel(
        hostId: uid,
        hostName: hostName,
        title: _titleCtrl.text.trim(),
        description: _descCtrl.text.trim(),
        category: 'Quick',
        budget: budget,
        currencyCode: currency,
        payType: _payType,
        hourlyRate: isHourly ? rate : null,
        workDurationHours: workDurationHours,
        duration: 'Flexible',
        location: geoPoint,
        address: addressOrPlace(_address, place?.parts),
        status: 'scanning',
        scheduledDate: scheduledAt,
        workerSlots: _workerSlots,
        ratePerSlot: budget,
      );

      // Photos first, so a gig is never posted with some of them missing.
      final List<String> images;
      try {
        images = await _imagesCtrl.uploadAll();
      } catch (e) {
        debugPrint('[PostGig] photo upload failed: $e');
        if (!mounted) return;
        setState(() => _posting = false);
        _showSnack('Couldn\'t upload the photos. Check your connection and try again.', isError: true);
        return;
      }

      // Public doc gets a ~1 km location; the exact one goes to its
      // private record (core/services/gig_location_privacy.dart).
      final docRef = await GigLocationPrivacy.createGig('quick_gigs', {
            ...gig.toMap(),
            ...routeFields(
              pickup: geoPoint,
              dropoff: _isRouteGig ? _dropoff : null,
              dropoffAddress: _dropoffAddress,
              dropoffPlace: dropPlace?.parts,
              isEdit: false,
            ),
            ...deliveryPaymentFields(
              isRouteGig: _isRouteGig,
              isEdit: false,
              payer: _payer,
              receiverName: _receiverNameCtrl.text,
              receiverPhone: _receiverPhoneCtrl.text,
            ),
            ...petInfoFields(
              isPetGig: _isPetGig,
              isEdit: false,
              info: _petEffective,
              notes: _petNotesCtrl.text,
            ),
            if (_taskTypeId != null && _taskTypeId != kOtherTaskTypeId)
              'taskTypeId': _taskTypeId,
            if (_taskTypeId == kOtherTaskTypeId && _customTaskType.isNotEmpty)
              'customTaskType': _customTaskType,
            if (images.isNotEmpty) 'images': images,
            if (place != null && place.parts.isNotEmpty) 'place': place.parts,
          });

      // Start smart dispatch in background (do not await)
      QuickGigMatchingService.startAutoSearch(
        gigId: docRef.id,
        gigLocation: geoPoint,
      );

      if (!mounted) return;
      setState(() => _posting = false);
      Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      setState(() => _posting = false);
      _showSnack('Couldn\'t post your gig. Check your connection and try again.');
    }
  }

  void _showSnack(String msg, {bool isError = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: isError
            ? Row(
                children: [
                  const Icon(Icons.error_outline_rounded, color: Colors.white, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(msg, style: const TextStyle(color: Colors.white)),
                  ),
                ],
              )
            : Text(msg),
        backgroundColor: isError
            ? Colors.redAccent
            : Theme.of(context).cardColor,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  void _showCountryMismatchDialog() {
    _errorPlayer.play(AssetSource('sounds/error-sound.mp3'));
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        contentPadding: const EdgeInsets.all(24),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.public_off_rounded,
                color: Colors.red,
                size: 40,
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Outside Your Country',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'You can only post gigs within your own country. Choose a location closer to you.',
              style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('OK', style: TextStyle(color: Colors.white)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _saveAsTemplate() async {
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) {
      _showSnack('Add a title before saving this as a template.', isError: true);
      return;
    }
    if (ContentFilterService.instance.check(title) ||
        ContentFilterService.instance.check(_descCtrl.text)) {
      showContentRejectionModal(context);
      return;
    }
    final budgetVal = double.tryParse(_budgetCtrl.text.trim()) ?? 0;
    if (budgetVal <= 0) {
      _showSnack('Enter an amount greater than 0 before saving this as a template.', isError: true);
      return;
    }
    // Capture before async gap.
    final currency = _gigCurrency;
    final name = await showDialog<String>(
      context: context,
      builder: (_) => TemplateNameDialog(initialName: title),
    );
    if (name == null || !mounted) return;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    try {
      await FirebaseFirestore.instance
          .collection('gig_templates')
          .add(
            GigTemplateModel(
              hostId: uid,
              gigType: 'quick',
              name: name.isNotEmpty ? name : title,
              title: title,
              description: _descCtrl.text.trim(),
              budget: budgetVal,
              currencyCode: currency,
              payType: _payType,
              hourlyRate: _payType == 'hourly' ? budgetVal : null,
              workDurationHours: double.tryParse(_workDurationCtrl.text.trim()),
              workerSlots: _workerSlots,
              createdAt: DateTime.now(),
            ).toMap(),
          );
      if (mounted) _showSnack('Template saved!');
    } catch (_) {
      if (mounted) _showSnack('Couldn\'t save the template. Try again.', isError: true);
    }
  }

  // ── Build ────────────────────────────────────────────────────────────────────
  /// Two equal buttons side by side; stacked on folded/narrow phones
  /// (< 340 dp) so their labels aren't cut to "Pick a d…".
  Widget _pair(Widget a, Widget b) {
    if (MediaQuery.sizeOf(context).width < 340) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [a, const SizedBox(height: 10), b],
      );
    }
    return Row(
      children: [
        Expanded(child: a),
        const SizedBox(width: 10),
        Expanded(child: b),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final bgColor = Theme.of(context).scaffoldBackgroundColor;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return Scaffold(
      backgroundColor: bgColor,
      appBar: AppBar(
        backgroundColor: bgColor,
        elevation: 0,
        leading: IconButton(
          icon: Icon(
            Icons.arrow_back_ios_new_rounded,
            color: kSub,
            size: 20,
          ),
          onPressed: () => Navigator.pop(context),
        ),
        title: Row(
          children: [
            // The badge is decoration; drop it on folded/narrow phones so
            // the title fits instead of overflowing the bar.
            if (MediaQuery.sizeOf(context).width >= 340) ...[
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: kAmber.withValues(alpha: 0.18),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.flash_on_rounded,
                  color: kAmber,
                  size: 17,
                ),
              ),
              const SizedBox(width: 10),
            ],
            Flexible(
              child: Text(
                'Post Quick Gig',
                maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  color: onSurface,
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Tutorial',
            icon: Icon(Icons.school_outlined, color: kSub, size: 22),
            onPressed: () =>
                context.read<TutorialController>().restart(quickGigFlow),
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ── Title ────────────────────────────────────────
                _SectionLabel('Title', required: true),
                const SizedBox(height: 10),
                TutorialAnchor(
                  id: 'postGig.title',
                  child: _buildTextField(
                    controller: _titleCtrl,
                    hint: 'e.g. Wash dishes after event',
                    validator: (v) => v == null || v.trim().isEmpty
                        ? 'Add a title so workers know what the gig is'
                        : null,
                  ),
                ),
                const SizedBox(height: 20),

                // ── Task type (GSIN) — hidden until the admin sets up task types ──
                TaskTypeField(
                  value: _taskTypeId,
                  onChanged: (v) => setState(() => _taskTypeId = v),
                  customValue: _customTaskType,
                  onCustomChanged: (v) => _customTaskType = v,
                ),

                // ── Description ───────────────────────────────────
                _SectionLabel('Description'),
                const SizedBox(height: 10),
                TutorialAnchor(
                  id: 'postGig.description',
                  child: _buildTextField(
                    controller: _descCtrl,
                    hint: 'Add any details the worker should know...',
                    maxLines: 3,
                  ),
                ),
                const SizedBox(height: 20),

                // ── Photos (optional) ─────────────────────────────
                ...[
                  _SectionLabel('Photos (optional)'),
                  const SizedBox(height: 6),
                  Text(
                    'Up to 5 — the place, the item or the task. Workers see them in the gig details.',
                    style: TextStyle(color: kSub.withValues(alpha: 0.8), fontSize: 12),
                  ),
                  const SizedBox(height: 10),
                  GigImagesPicker(controller: _imagesCtrl, accentColor: kGold),
                  const SizedBox(height: 20),
                ],

                // ── Pay type ─────────────────────────────────────────
                _SectionLabel('Pay Type'),
                const SizedBox(height: 10),
                _buildPayTypeToggle(),
                const SizedBox(height: 20),

                // ── Amount ────────────────────────────────────────
                _SectionLabel(
                  _payType == 'hourly' ? 'Hourly Rate (per hour)' : 'Amount',
                  required: true,
                ),
                const SizedBox(height: 6),
                Text(
                  _payType == 'hourly'
                      ? 'How much you\'ll pay per hour worked — the final payout is based on actual tracked time.'
                      : 'Total amount you\'ll pay for this gig, regardless of how long it takes.',
                  style: TextStyle(
                    color: kSub.withValues(alpha: 0.8),
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 10),
                TutorialAnchor(
                  id: 'postGig.amount',
                  child: _buildTextField(
                    controller: _budgetCtrl,
                    hint: '0.00',
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(
                        RegExp(r'^\d+\.?\d{0,2}'),
                      ),
                    ],
                    validator: (v) {
                      if (v == null || v.trim().isEmpty) return 'Enter how much you\'ll pay';
                      final n = double.tryParse(v.trim());
                      if (n == null || n <= 0) return 'Enter an amount greater than 0';
                      return null;
                    },
                    prefix: Text(
                      '${CurrencyFormatter.symbol(_watchGigCurrency())} ',
                      style: TextStyle(
                        color: kAmberText,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 20),

                // ── Work duration ────────────────────────────────────
                _SectionLabel('Work Duration (optional)'),
                const SizedBox(height: 6),
                Text(
                  'Roughly how long this gig will take — just a heads-up for workers, not a minimum or a commitment.',
                  style: TextStyle(
                    color: kSub.withValues(alpha: 0.8),
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 10),
                _buildTextField(
                  controller: _workDurationCtrl,
                  hint: 'e.g. 4',
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(
                      RegExp(r'^\d+\.?\d{0,2}'),
                    ),
                  ],
                  prefix: Text(
                    '~',
                    style: TextStyle(
                      color: kAmberText,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(height: 20),

                // ── Workers needed ─────────────────────────────────
                _SectionLabel('Workers Needed'),
                const SizedBox(height: 6),
                Text(
                  'Each worker is paid the amount above independently',
                  style: TextStyle(
                    color: kSub.withValues(alpha: 0.8),
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 12),
                TutorialAnchor(
                  id: 'postGig.workerSlots',
                  child: _buildWorkerSlotsStepper(),
                ),
                const SizedBox(height: 20),

                // ── Schedule ──────────────────────────────────────
                Row(
                  children: [
                    _SectionLabel('Schedule', required: true),
                  ],
                ),
                const SizedBox(height: 10),
                TutorialAnchor(
                  id: 'postGig.schedule',
                  child: _buildScheduleRow(),
                ),
                const SizedBox(height: 20),

                // ── Location ──────────────────────────────────────
                _SectionLabel(
                  _isRouteGig ? 'Pick-up point' : 'Location',
                  required: true,
                ),
                const SizedBox(height: 10),
                TutorialAnchor(
                  id: 'postGig.location',
                  child: _buildLocationSection(),
                ),
                if (_isRouteGig) _buildDropoffSection(),
                if (_isPetGig) _buildPetSection(),
                const SizedBox(height: 36),

                // ── Dispatch Button ───────────────────────────────
                TutorialAnchor(
                  id: 'postGig.submit',
                  child: SizedBox(
                    width: double.infinity,
                    height: 54,
                    child: ElevatedButton.icon(
                      onPressed: _posting ? null : _submit,
                      icon: _posting
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                color: Colors.black,
                                strokeWidth: 2.5,
                              ),
                            )
                          : const Icon(Icons.send_rounded, size: 18),
                      label: Text(
                        _posting ? 'Posting...' : 'Post Quick Gig',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: kAmber,
                        foregroundColor: Colors.black,
                        disabledBackgroundColor: kAmber.withValues(alpha: 0.4),
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(30),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                // ── Save as Template ──────────────────────────────
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: OutlinedButton.icon(
                    onPressed: _posting ? null : _saveAsTemplate,
                    icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                    label: const Text(
                      'Save as Template',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: kAmber,
                      side: BorderSide(color: kAmber.withValues(alpha: 0.6)),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(30),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 28),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── Schedule Row ──────────────────────────────────────────────────────────────
  Widget _buildScheduleRow() {
    final cardColor = Theme.of(context).cardColor;
    final borderColor = Theme.of(context).dividerColor;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final dateSet = _scheduledDate != null;
    final timeSet = _scheduledTime != null;
    final dateLabel = dateSet
        ? DateFormat('EEE, MMM d').format(_scheduledDate!)
        : 'Pick a date';
    final timeLabel = timeSet ? _scheduledTime!.format(context) : 'Pick a time';

    return _pair(
      // Date button
      GestureDetector(
        onTap: _pickDate,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            color: dateSet ? kAmber.withValues(alpha: 0.08) : cardColor,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: dateSet ? kAmber.withValues(alpha: 0.6) : borderColor,
              width: dateSet ? 1.5 : 1,
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.calendar_today_rounded,
                color: dateSet ? kAmber : kSub,
                size: 16,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  dateLabel,
                  style: TextStyle(
                    color: dateSet ? onSurface : kSub,
                    fontSize: 13,
                    fontWeight: dateSet
                        ? FontWeight.w600
                        : FontWeight.normal,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (dateSet)
                GestureDetector(
                  onTap: () => setState(() => _scheduledDate = null),
                  child: Icon(
                    Icons.close_rounded,
                    color: kSub,
                    size: 14,
                  ),
                ),
            ],
          ),
        ),
      ),
      // Time button
      GestureDetector(
        onTap: _pickTime,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            color: timeSet ? kAmber.withValues(alpha: 0.08) : cardColor,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: timeSet ? kAmber.withValues(alpha: 0.6) : borderColor,
              width: timeSet ? 1.5 : 1,
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.access_time_rounded,
                color: timeSet ? kAmber : kSub,
                size: 16,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  timeLabel,
                  style: TextStyle(
                    color: timeSet ? onSurface : kSub,
                    fontSize: 13,
                    fontWeight: timeSet
                        ? FontWeight.w600
                        : FontWeight.normal,
                  ),
                ),
              ),
              if (timeSet)
                GestureDetector(
                  onTap: () => setState(() => _scheduledTime = null),
                  child: Icon(
                    Icons.close_rounded,
                    color: kSub,
                    size: 14,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Location Section ──────────────────────────────────────────────────────────
  Widget _buildLocationSection() {
    final cardColor = Theme.of(context).cardColor;
    final borderColor = Theme.of(context).dividerColor;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final hasError = !_useMapLocation && _locationError != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Address card
        GestureDetector(
          onTap: hasError ? _fetchGpsLocation : null,
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: cardColor,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: hasError
                    ? Colors.redAccent.withValues(alpha: 0.5)
                    : borderColor,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color:
                        (_useMapLocation
                                ? kBlue
                                : (hasError ? Colors.redAccent : kAmber))
                            .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    _useMapLocation
                        ? Icons.map_outlined
                        : (hasError
                              ? Icons.location_off_outlined
                              : Icons.location_on_rounded),
                    color: _useMapLocation
                        ? kBlue
                        : (hasError ? Colors.redAccent : kAmber),
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _loadingLocation
                      ? Row(
                          children: [
                            SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                color: kAmber,
                                strokeWidth: 2,
                              ),
                            ),
                            SizedBox(width: 10),
                            Text(
                              'Detecting location...',
                              style: TextStyle(color: kSub, fontSize: 13),
                            ),
                          ],
                        )
                      : hasError
                      ? Text(
                          _locationError!,
                          style: TextStyle(
                            color: kErrorText,
                            fontSize: 13,
                          ),
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _address.isNotEmpty ? _address : 'Location ready',
                              style: TextStyle(color: onSurface, fontSize: 13),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _useMapLocation
                                  ? 'Map-selected location'
                                  : 'Current GPS location',
                              style: TextStyle(
                                color: _useMapLocation ? kBlue : kSub,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),

        // Mode toggle buttons
        _pair(
          _LocationModeButton(
            icon: Icons.my_location_rounded,
            label: 'Use My Location',
            active: !_useMapLocation,
            accentColor: kAmber,
            onTap: () {
              setState(() {
                _useMapLocation = false;
                if (_gpsPosition != null && _gpsAddress.isNotEmpty) {
                  _address = _gpsAddress;
                }
              });
              if (_gpsPosition == null) _fetchGpsLocation();
            },
          ),
          _LocationModeButton(
            icon: Icons.map_outlined,
            label: 'Select on Map',
            active: _useMapLocation,
            accentColor: kBlue,
            onTap: _openMapPicker,
          ),
        ),
      ],
    );
  }

  // ── Pay type toggle ────────────────────────────────────────────────────────
  Widget _buildPayTypeToggle() {
    final cardColor = Theme.of(context).cardColor;
    final borderColor = Theme.of(context).dividerColor;
    final textColor = Theme.of(context).colorScheme.onSurface;

    Widget segment(String label, String value) {
      final selected = _payType == value;
      return Expanded(
        child: GestureDetector(
          onTap: () => setState(() => _payType = value),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(
              color: selected ? kAmber.withValues(alpha: 0.15) : cardColor,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: selected ? kAmber : borderColor),
            ),
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: selected ? kAmber : textColor,
                fontSize: 13,
                fontWeight: selected ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        segment('Flat Rate', 'flat'),
        const SizedBox(width: 10),
        segment('Hourly Rate', 'hourly'),
      ],
    );
  }

  // ── Text Field Builder ────────────────────────────────────────────────────────
  Widget _buildTextField({
    required TextEditingController controller,
    String? hint,
    int maxLines = 1,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
    String? Function(String?)? validator,
    Widget? prefix,
  }) {
    final cardColor = Theme.of(context).cardColor;
    final borderColor = Theme.of(context).dividerColor;
    final textColor = Theme.of(context).colorScheme.onSurface;

    return TextFormField(
      controller: controller,
      maxLines: maxLines,
      keyboardType: keyboardType,
      inputFormatters: inputFormatters,
      validator: validator,
      style: TextStyle(color: textColor, fontSize: 14),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(
          color: textColor.withValues(alpha: 0.35),
          fontSize: 14,
        ),
        prefix: prefix,
        filled: true,
        fillColor: cardColor,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 14,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: borderColor),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: borderColor),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: kAmber, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Colors.redAccent, width: 1.5),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Colors.redAccent, width: 1.5),
        ),
        errorStyle: TextStyle(color: kErrorText, fontSize: 11),
      ),
    );
  }

  // ── Worker Slots Stepper ──────────────────────────────────────────────────────
  Widget _buildWorkerSlotsStepper() {
    final cardColor = Theme.of(context).cardColor;
    final borderColor = Theme.of(context).dividerColor;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final currencyCode = _gigCurrency;
    final rate = double.tryParse(_budgetCtrl.text.trim()) ?? 0;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor),
      ),
      child: Row(
        children: [
          _StepperButton(
            icon: Icons.remove_rounded,
            onTap: _workerSlots > 1
                ? () => setState(() => _workerSlots--)
                : null,
          ),
          Expanded(
            child: Column(
              children: [
                Text(
                  '$_workerSlots ${_workerSlots == 1 ? 'worker' : 'workers'}',
                  style: TextStyle(
                    color: onSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                if (rate > 0 && _workerSlots > 1)
                  Text(
                    'Total: ${CurrencyFormatter.format(rate * _workerSlots, currencyCode)}',
                    style: TextStyle(
                      color: kSub.withValues(alpha: 0.8),
                      fontSize: 11,
                    ),
                  ),
              ],
            ),
          ),
          _StepperButton(
            icon: Icons.add_rounded,
            onTap: _workerSlots < 50
                ? () => setState(() => _workerSlots++)
                : null,
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Section Label
// ─────────────────────────────────────────────────────────────────────────────
class _SectionLabel extends StatelessWidget {
  final String text;
  /// Shows a red * after the label (field must be filled to post).
  final bool required;
  const _SectionLabel(this.text, {this.required = false});

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      color: Theme.of(context).colorScheme.onSurface,
      fontSize: 15,
      fontWeight: FontWeight.bold,
    );
    if (!required) return Text(text, style: style);
    return Semantics(
      label: '$text, required',
      excludeSemantics: true,
      child: Text.rich(
        TextSpan(
          text: text,
          children: const [
            TextSpan(text: ' *', style: TextStyle(color: _kRequiredRed)),
          ],
        ),
        style: style,
      ),
    );
  }
}

/// Red for the required-field asterisk (readable on light and dark).
const _kRequiredRed = Color(0xFFE53935);

// ─────────────────────────────────────────────────────────────────────────────
//  Stepper Button (worker slots +/-)
// ─────────────────────────────────────────────────────────────────────────────
class _StepperButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  const _StepperButton({required this.icon, this.onTap});

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: kAmber.withValues(alpha: enabled ? 0.12 : 0.05),
          shape: BoxShape.circle,
        ),
        child: Icon(
          icon,
          color: enabled ? kAmber : kSub.withValues(alpha: 0.4),
          size: 18,
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Location Mode Button
// ─────────────────────────────────────────────────────────────────────────────
class _LocationModeButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final Color accentColor;
  final VoidCallback onTap;

  const _LocationModeButton({
    required this.icon,
    required this.label,
    required this.active,
    required this.accentColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 14),
        decoration: BoxDecoration(
          color: active
              ? accentColor.withValues(alpha: 0.1)
              : Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: active
                ? accentColor.withValues(alpha: 0.6)
                : Theme.of(context).dividerColor,
            width: active ? 1.5 : 1,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: active ? accentColor : kSub, size: 16),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                style: TextStyle(
                  color: active ? accentColor : kSub,
                  fontSize: 12,
                  fontWeight: active ? FontWeight.w600 : FontWeight.normal,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Map Picker
// ─────────────────────────────────────────────────────────────────────────────
class _SavedLocation {
  final LatLng position;
  final String address;
  const _SavedLocation({required this.position, required this.address});
}

class _PickedLocation {
  final LatLng position;
  final String address;

  const _PickedLocation({required this.position, required this.address});
}

class _MapPickerScreen extends StatefulWidget {
  final LatLng? initialPosition;
  const _MapPickerScreen({this.initialPosition});

  @override
  State<_MapPickerScreen> createState() => _MapPickerScreenState();
}

class _MapPickerScreenState extends State<_MapPickerScreen> {
  GoogleMapController? _googleMapController;
  bool _useGoogleMaps = true;
  final _osmController = fm.MapController();
  bool _osmMapReady = false;
  final _searchCtrl = TextEditingController();
  late LatLng _picked;
  String _address = '';
  bool _geocoding = false;
  bool _searching = false;
  String? _searchError;
  LatLng? _myLocation;
  int _geocodeRequestId = 0;
  Timer? _debounce;
  Timer? _searchDebounce;
  // Skips the geocode that would otherwise fire immediately after the
  // explicit initState() lookup, or after a search/recenter jump that
  // already has (or doesn't need) its own address.
  bool _suppressNextGeocode = false;
  List<Map<String, dynamic>> _placeSuggestions = [];
  bool _showSuggestions = false;
  _SavedLocation? _recentLocation;
  _SavedLocation? _favoriteLocation;
  bool _showQuickPicks = false;
  bool _locationLocked = false;
  final _searchFocusNode = FocusNode();

  static final _defaultCenter = LatLng(14.5995, 120.9842);

  @override
  void initState() {
    super.initState();
    _picked = widget.initialPosition ?? _defaultCenter;
    _geocodePosition(_picked);
    GmsAvailability.isAvailable.then((v) {
      if (mounted) setState(() => _useGoogleMaps = v);
    });
    _loadSavedLocations();
    _searchFocusNode.addListener(_onSearchFocusChanged);
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _debounce?.cancel();
    _googleMapController?.dispose();
    _osmController.dispose();
    _searchCtrl.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  Future<void> _recenterToMyLocation() async {
    if (_myLocation != null) {
      if (_useGoogleMaps) {
        _googleMapController?.animateCamera(
          CameraUpdate.newLatLngZoom(_myLocation!, 14.0),
        );
      } else if (_osmMapReady) {
        _osmController.move(
          ll.LatLng(_myLocation!.latitude, _myLocation!.longitude),
          14.0,
        );
      }
      return;
    }
    try {
      bool enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) return;
      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever)
        return;
      final pos = await currentPositionOrLastKnown();
      if (!mounted) return;
      setState(() => _myLocation = LatLng(pos.latitude, pos.longitude));
      if (_useGoogleMaps) {
        _googleMapController?.animateCamera(
          CameraUpdate.newLatLngZoom(_myLocation!, 14.0),
        );
      } else if (_osmMapReady) {
        _osmController.move(
          ll.LatLng(_myLocation!.latitude, _myLocation!.longitude),
          14.0,
        );
      }
    } catch (_) {}
  }

  // Builds a clean short address from a Nominatim result, preferring the
  // specific place name over the raw display_name blob. Returns '' if the
  // result carries no usable naming at all.
  String _formatNominatimResult(Map<String, dynamic> data) {
    final addrObj = data['address'] as Map<String, dynamic>?;
    final placeName = data['name'] as String?;
    final displayName = data['display_name'] as String?;
    String? roadPart;
    if (addrObj != null) {
      final houseNumber = addrObj['house_number'] as String?;
      final road =
          (addrObj['road'] ?? addrObj['pedestrian'] ?? addrObj['footway'])
              as String?;
      if (houseNumber != null &&
          houseNumber.isNotEmpty &&
          road != null &&
          road.isNotEmpty) {
        roadPart = '$houseNumber $road';
      } else if (road != null && road.isNotEmpty) {
        roadPart = road;
      }
    }
    final parts = [
      if (placeName != null && placeName.isNotEmpty) placeName,
      roadPart,
      if (addrObj != null) ...[
        addrObj['suburb'] ?? addrObj['neighbourhood'],
        addrObj['city'] ?? addrObj['town'] ?? addrObj['village'],
        addrObj['state'],
      ],
    ].whereType<String>().where((s) => s.isNotEmpty).toList();
    if (parts.isNotEmpty) return parts.join(', ');
    if (displayName != null && displayName.isNotEmpty) return displayName;
    return '';
  }

  // Returns a specificity score for a Nominatim result — higher means more
  // specific. Used to pick the best result when multiple candidates are returned.
  int _nominatimSpecificity(Map<String, dynamic> result) {
    final addr = result['address'] as Map<String, dynamic>? ?? {};
    if (addr.containsKey('house_number')) return 5;
    final cls = result['class'] as String? ?? '';
    if (cls == 'building') return 4;
    if (addr.containsKey('road') ||
        addr.containsKey('pedestrian') ||
        addr.containsKey('footway'))
      return 3;
    if (addr.containsKey('suburb') || addr.containsKey('neighbourhood'))
      return 2;
    if (addr.containsKey('city') ||
        addr.containsKey('town') ||
        addr.containsKey('village'))
      return 1;
    return 0;
  }

  Future<void> _fetchSuggestions(String input) async {
    // if (kIsWeb) { return; } // Places API blocked by CORS on web
    if (input.trim().length < 2) {
      if (_showSuggestions) {
        setState(() {
          _placeSuggestions = [];
          _showSuggestions = false;
        });
      }
      return;
    }
    final bias = _myLocation ?? _picked;
    final uri =
        Uri.parse(
          'https://maps.googleapis.com/maps/api/place/autocomplete/json',
        ).replace(
          queryParameters: {
            'input': input.trim(),
            'key': kGoogleMapsApiKey,
            'components': 'country:ph',
            'location': '${bias.latitude},${bias.longitude}',
            'radius': '50000',
            'language': 'en',
          },
        );
    try {
      final res = await http.get(uri);
      if (!mounted) return;
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final status = data['status'] as String? ?? '';
      if (status != 'OK' && status != 'ZERO_RESULTS') {
        // Logs the exact reason (e.g. REQUEST_DENIED, API_NOT_ACTIVATED)
        // so you can see it in the debug console.
        debugPrint(
          '[Places] status=$status msg=${data['error_message'] ?? ''}',
        );
        return;
      }
      final predictions = (data['predictions'] as List? ?? [])
          .cast<Map<String, dynamic>>();
      debugPrint(
        '[Places] got ${predictions.length} predictions, showing=${predictions.isNotEmpty}',
      );
      setState(() {
        _placeSuggestions = predictions;
        _showSuggestions = predictions.isNotEmpty;
      });
    } catch (e) {
      debugPrint('[Places] network error: $e');
    }
  }

  Future<void> _selectSuggestion(Map<String, dynamic> prediction) async {
    final placeId = prediction['place_id'] as String;
    final description = prediction['description'] as String;
    _searchCtrl.text = description;
    setState(() {
      _placeSuggestions = [];
      _showSuggestions = false;
      _searching = true;
      _searchError = null;
    });
    FocusScope.of(context).unfocus();
    try {
      final uri =
          Uri.parse(
            'https://maps.googleapis.com/maps/api/place/details/json',
          ).replace(
            queryParameters: {
              'place_id': placeId,
              'fields': 'name,formatted_address,geometry',
              'key': kGoogleMapsApiKey,
              'language': 'en',
            },
          );
      final res = await http.get(uri);
      if (!mounted) return;
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final result = body['result'] as Map<String, dynamic>?;
      if (result == null) {
        setState(() {
          _searchError = 'Could not get location details. Try again.';
          _searching = false;
        });
        return;
      }
      final loc = ((result['geometry'] as Map)['location']) as Map;
      final point = LatLng(
        (loc['lat'] as num).toDouble(),
        (loc['lng'] as num).toDouble(),
      );
      final formattedAddress =
          result['formatted_address'] as String? ?? description;
      _suppressNextGeocode = true;
      setState(() {
        _picked = point;
        _address = formattedAddress;
        _searching = false;
        _locationLocked = true;
      });
      if (_useGoogleMaps) {
        _googleMapController?.animateCamera(
          CameraUpdate.newLatLngZoom(point, 18.0),
        );
      } else if (_osmMapReady) {
        _osmController.move(ll.LatLng(point.latitude, point.longitude), 18.0);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _searchError = 'Could not find location. Try again.';
        _searching = false;
      });
    }
  }

  Future<void> _searchAddress() async {
    // Prefer an already-fetched autocomplete result over a fresh geocode.
    if (_placeSuggestions.isNotEmpty) {
      await _selectSuggestion(_placeSuggestions.first);
      return;
    }
    final query = _searchCtrl.text.trim();
    if (query.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _searching = true;
      _searchError = null;
    });
    try {
      final uri = Uri.parse('https://nominatim.openstreetmap.org/search')
          .replace(
            queryParameters: {
              'q': query,
              'format': 'json',
              'limit': '5',
              'addressdetails': '1',
            },
          );
      final res = await http.get(
        uri,
        headers: {'User-Agent': 'giggre_app/1.0'},
      );
      if (!mounted) return;
      final data = jsonDecode(res.body) as List;
      if (data.isEmpty) {
        setState(() {
          _searchError = 'No results found. Try a different address.';
          _searching = false;
        });
        return;
      }
      // Pick the most specific result (specific address > road > neighbourhood > city).
      final sorted =
          List<Map<String, dynamic>>.from(data.cast<Map<String, dynamic>>())
            ..sort(
              (a, b) =>
                  _nominatimSpecificity(b).compareTo(_nominatimSpecificity(a)),
            );
      final result = sorted.first;
      final lat = double.parse(result['lat'] as String);
      final lon = double.parse(result['lon'] as String);
      final point = LatLng(lat, lon);
      // The search result already carries a reliable address — use it
      // directly instead of depending on a second reverse-geocode call
      // that can independently fail and mask a perfectly good result.
      final formatted = _formatNominatimResult(result);
      _suppressNextGeocode = true;
      setState(() {
        _picked = point;
        _address = formatted.isNotEmpty ? formatted : query;
        _searching = false;
        _locationLocked = true;
      });
      if (_useGoogleMaps) {
        _googleMapController?.animateCamera(
          CameraUpdate.newLatLngZoom(point, 18.0),
        );
      } else if (_osmMapReady) {
        _osmController.move(ll.LatLng(point.latitude, point.longitude), 18.0);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _searchError = 'Could not find location. Try again.';
        _searching = false;
      });
    }
  }

  Future<void> _geocodePosition(LatLng pos) async {
    if (!mounted) return;
    final requestId = ++_geocodeRequestId;
    setState(() => _geocoding = true);
    // Google first (core/utils/google_geocode.dart); Nominatim below if it fails.
    final g = await googleReverseGeocode(pos.latitude, pos.longitude);
    if (!mounted || requestId != _geocodeRequestId) return;
    if (g != null && g.address.isNotEmpty) {
      setState(() {
        _address = g.address;
        _geocoding = false;
      });
      return;
    }
    try {
      final uri = Uri.parse(
        'https://nominatim.openstreetmap.org/reverse'
        '?lat=${pos.latitude}&lon=${pos.longitude}&format=json&zoom=18&addressdetails=1',
      );
      final res = await http.get(
        uri,
        headers: {'User-Agent': 'giggre_app/1.0'},
      );
      if (!mounted || requestId != _geocodeRequestId) return;
      String address = 'Selected location';
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final formatted = _formatNominatimResult(data);
        if (formatted.isNotEmpty) address = formatted;
      }
      if (requestId != _geocodeRequestId) return;
      setState(() {
        _address = address;
        _geocoding = false;
      });
    } catch (e) {
      if (!mounted || requestId != _geocodeRequestId) return;
      setState(() {
        _address = 'Could not get address';
        _geocoding = false;
      });
    }
  }

  // ── Saved locations ──────────────────────────────────────────────────────────
  Future<void> _loadSavedLocations() async {
    final prefs = await SharedPreferences.getInstance();
    final recentLat = prefs.getDouble('map_picker_recent_lat');
    final recentLng = prefs.getDouble('map_picker_recent_lng');
    final recentAddr = prefs.getString('map_picker_recent_address');
    final favLat = prefs.getDouble('map_picker_fav_lat');
    final favLng = prefs.getDouble('map_picker_fav_lng');
    final favAddr = prefs.getString('map_picker_fav_address');
    if (!mounted) return;
    setState(() {
      if (recentLat != null && recentLng != null && recentAddr != null) {
        _recentLocation = _SavedLocation(
          position: LatLng(recentLat, recentLng),
          address: recentAddr,
        );
      }
      if (favLat != null && favLng != null && favAddr != null) {
        _favoriteLocation = _SavedLocation(
          position: LatLng(favLat, favLng),
          address: favAddr,
        );
      }
    });
  }

  Future<void> _saveRecentLocation() async {
    if (_address.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('map_picker_recent_lat', _picked.latitude);
    await prefs.setDouble('map_picker_recent_lng', _picked.longitude);
    await prefs.setString('map_picker_recent_address', _address);
  }

  Future<void> _saveFavoriteLocation() async {
    if (_address.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('map_picker_fav_lat', _picked.latitude);
    await prefs.setDouble('map_picker_fav_lng', _picked.longitude);
    await prefs.setString('map_picker_fav_address', _address);
    if (!mounted) return;
    setState(
      () => _favoriteLocation = _SavedLocation(
        position: _picked,
        address: _address,
      ),
    );
  }

  Future<void> _clearFavoriteLocation() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('map_picker_fav_lat');
    await prefs.remove('map_picker_fav_lng');
    await prefs.remove('map_picker_fav_address');
    if (!mounted) return;
    setState(() => _favoriteLocation = null);
  }

  void _onSearchFocusChanged() {
    if (!mounted) return;
    if (_searchFocusNode.hasFocus && _searchCtrl.text.isEmpty) {
      setState(() => _showQuickPicks = true);
    } else if (!_searchFocusNode.hasFocus) {
      setState(() => _showQuickPicks = false);
    }
  }

  void _selectQuickPick(_SavedLocation loc) {
    _searchCtrl.clear();
    FocusScope.of(context).unfocus();
    _suppressNextGeocode = true;
    setState(() {
      _picked = loc.position;
      _address = loc.address;
      _showQuickPicks = false;
      _searchError = null;
      _placeSuggestions = [];
      _showSuggestions = false;
      _locationLocked = true;
    });
    if (_useGoogleMaps) {
      _googleMapController?.animateCamera(
        CameraUpdate.newLatLngZoom(loc.position, 18.0),
      );
    } else if (_osmMapReady) {
      _osmController.move(
        ll.LatLng(loc.position.latitude, loc.position.longitude),
        18.0,
      );
    }
  }

  bool _isFavoriteCurrentLocation() {
    if (_favoriteLocation == null) return false;
    const eps = 0.00001;
    return (_favoriteLocation!.position.latitude - _picked.latitude).abs() <
            eps &&
        (_favoriteLocation!.position.longitude - _picked.longitude).abs() < eps;
  }

  // Called continuously while the map is being dragged — the pin is fixed
  // at screen-center, so whatever's under it is always the current pick.
  void _onCameraMoved(LatLng center) {
    if (_locationLocked) return;
    setState(() {
      _picked = center;
      _showQuickPicks = false;
    });
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 600), () {
      if (_suppressNextGeocode) {
        _suppressNextGeocode = false;
        return;
      }
      _geocodePosition(_picked);
    });
  }

  // Google Maps reports when the camera has settled — resolve immediately
  // instead of waiting out the debounce window.
  void _onCameraIdle() {
    if (_locationLocked) return;
    _debounce?.cancel();
    if (_suppressNextGeocode) {
      _suppressNextGeocode = false;
      return;
    }
    _geocodePosition(_picked);
  }

  Widget _buildOsmMap() {
    return fm.FlutterMap(
      mapController: _osmController,
      options: fm.MapOptions(
        initialCenter: ll.LatLng(_picked.latitude, _picked.longitude),
        initialZoom: 16.0,
        onMapReady: () {
          if (mounted) setState(() => _osmMapReady = true);
        },
        onPositionChanged: (camera, hasGesture) {
          if (!hasGesture) return;
          _onCameraMoved(
            LatLng(camera.center.latitude, camera.center.longitude),
          );
        },
      ),
      children: [
        fm.TileLayer(
          urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
          userAgentPackageName: 'com.giggre.mobile',
        ),
        if (_locationLocked)
          fm.MarkerLayer(
            markers: [
              fm.Marker(
                point: ll.LatLng(_picked.latitude, _picked.longitude),
                width: 44,
                height: 44,
                alignment: Alignment.bottomCenter,
                child: const Icon(
                  Icons.location_pin,
                  color: Colors.red,
                  size: 44,
                  shadows: [
                    Shadow(
                      color: Colors.black45,
                      blurRadius: 6,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
              ),
            ],
          ),
      ],
    );
  }

  void _confirm() {
    _saveRecentLocation();
    Navigator.pop(
      context,
      _PickedLocation(
        position: _picked,
        address: _address.isNotEmpty ? _address : 'Selected location',
      ),
    );
  }

  Widget _buildQuickPicksList() {
    final cardColor = Theme.of(context).cardColor;
    final borderColor = Theme.of(context).dividerColor;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final hasFav = _favoriteLocation != null;
    final hasRecent = _recentLocation != null;

    Widget tile({
      required IconData icon,
      required Color iconColor,
      required String label,
      required String address,
      required VoidCallback onTap,
    }) {
      return InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Icon(icon, size: 18, color: iconColor),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        color: onSurface.withValues(alpha: 0.55),
                        fontSize: 10,
                        fontWeight: FontWeight.w500,
                        letterSpacing: 0.3,
                      ),
                    ),
                    Text(
                      address,
                      style: TextStyle(
                        color: onSurface,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.only(top: 4),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hasFav)
              tile(
                icon: Icons.star_rounded,
                iconColor: const Color(0xFFF59E0B),
                label: 'Default Location',
                address: _favoriteLocation!.address,
                onTap: () => _selectQuickPick(_favoriteLocation!),
              ),
            if (hasFav && hasRecent) Divider(height: 1, color: borderColor),
            if (hasRecent)
              tile(
                icon: Icons.history_rounded,
                iconColor: kSub,
                label: 'Recent',
                address: _recentLocation!.address,
                onTap: () => _selectQuickPick(_recentLocation!),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bgColor = Theme.of(context).scaffoldBackgroundColor;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final cardColor = Theme.of(context).cardColor;
    final borderColor = Theme.of(context).dividerColor;

    return Scaffold(
      backgroundColor: bgColor,
      appBar: AppBar(
        backgroundColor: bgColor,
        elevation: 0,
        leading: IconButton(
          icon: Icon(
            Icons.arrow_back_ios_new_rounded,
            color: kSub,
            size: 20,
          ),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          'Select Location',
          style: TextStyle(
            color: onSurface,
            fontWeight: FontWeight.bold,
            fontSize: 16,
          ),
        ),
      ),
      body: Stack(
        children: [
          // ── Map ──────────────────────────────────────────────
          _useGoogleMaps
              ? GoogleMap(
                  style: Theme.of(context).brightness == Brightness.dark
                      ? kDarkMapStyle
                      : null,
                  onMapCreated: (controller) =>
                      _googleMapController = controller,
                  initialCameraPosition: CameraPosition(
                    target: _picked,
                    zoom: 16.0,
                  ),
                  myLocationEnabled: true,
                  myLocationButtonEnabled: false,
                  zoomControlsEnabled: false,
                  onCameraMove: (position) => _onCameraMoved(position.target),
                  onCameraIdle: _onCameraIdle,
                  markers: _locationLocked
                      ? {
                          Marker(
                            markerId: const MarkerId('selected'),
                            position: _picked,
                          ),
                        }
                      : {},
                )
              : _buildOsmMap(),

          // ── Fixed center pin — only shown when location is not locked;
          // once locked a real map marker is used instead. ─────────────
          if (!_locationLocked)
            IgnorePointer(
              child: Align(
                alignment: Alignment.center,
                child: Transform.translate(
                  offset: const Offset(0, -20),
                  child: const Icon(
                    Icons.location_pin,
                    color: Colors.red,
                    size: 44,
                    shadows: [
                      Shadow(
                        color: Colors.black45,
                        blurRadius: 6,
                        offset: Offset(0, 2),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // ── Search bar ───────────────────────────────────────
          Positioned(
            top: 16,
            left: 16,
            right: 16,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  decoration: BoxDecoration(
                    color: cardColor,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: borderColor),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.08),
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: TextField(
                    controller: _searchCtrl,
                    focusNode: _searchFocusNode,
                    onTap: () {
                      if (_searchCtrl.text.isEmpty) {
                        setState(() => _showQuickPicks = true);
                      }
                    },
                    onChanged: (value) {
                      _searchDebounce?.cancel();
                      if (value.trim().isEmpty) {
                        setState(() {
                          _placeSuggestions = [];
                          _showSuggestions = false;
                          _showQuickPicks = true;
                        });
                        return;
                      }
                      setState(() => _showQuickPicks = false);
                      _searchDebounce = Timer(
                        const Duration(milliseconds: 350),
                        () => _fetchSuggestions(value),
                      );
                    },
                    onSubmitted: (_) => _searchAddress(),
                    style: TextStyle(color: onSurface, fontSize: 13),
                    decoration: InputDecoration(
                      hintText: 'Search address or place...',
                      hintStyle: TextStyle(
                        color: onSurface.withValues(alpha: 0.4),
                        fontSize: 13,
                      ),
                      prefixIcon: Icon(
                        Icons.search_rounded,
                        color: kSub,
                        size: 20,
                      ),
                      suffixIcon: _searching
                          ? const Padding(
                              padding: EdgeInsets.all(12),
                              child: SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  color: kAmber,
                                  strokeWidth: 2,
                                ),
                              ),
                            )
                          : IconButton(
                              icon: const Icon(
                                Icons.arrow_forward_rounded,
                                color: kAmber,
                                size: 20,
                              ),
                              onPressed: _searchAddress,
                            ),
                      border: InputBorder.none,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 14,
                      ),
                    ),
                  ),
                ),
                if (_showQuickPicks &&
                    (_favoriteLocation != null || _recentLocation != null))
                  _buildQuickPicksList(),
                if (_searchError != null)
                  Container(
                    margin: const EdgeInsets.only(top: 6),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: cardColor,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: Colors.redAccent.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Text(
                      _searchError!,
                      style: TextStyle(
                        color: kErrorText,
                        fontSize: 12,
                      ),
                    ),
                  ),
                if (_showSuggestions && _placeSuggestions.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(top: 4),
                    decoration: BoxDecoration(
                      color: cardColor,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: borderColor),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.08),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: ListView.separated(
                        shrinkWrap: true,
                        padding: EdgeInsets.zero,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: _placeSuggestions.length > 5
                            ? 5
                            : _placeSuggestions.length,
                        separatorBuilder: (_, _) =>
                            Divider(height: 1, color: borderColor),
                        itemBuilder: (context, index) {
                          final p = _placeSuggestions[index];
                          final mainText =
                              (p['structured_formatting'] as Map?)?['main_text']
                                  as String? ??
                              p['description'] as String? ??
                              '';
                          final secondaryText =
                              (p['structured_formatting']
                                      as Map?)?['secondary_text']
                                  as String?;
                          return InkWell(
                            onTap: () => _selectSuggestion(p),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.location_on_outlined,
                                    size: 18,
                                    color: kSub,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          mainText,
                                          style: TextStyle(
                                            color: onSurface,
                                            fontSize: 13,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                        if (secondaryText != null &&
                                            secondaryText.isNotEmpty)
                                          Text(
                                            secondaryText,
                                            style: TextStyle(
                                              color: onSurface.withValues(
                                                alpha: 0.55,
                                              ),
                                              fontSize: 11,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
              ],
            ),
          ),

          // ── Recenter button ───────────────────────────────────
          Positioned(
            bottom: 100,
            right: 16,
            child: GestureDetector(
              onTap: _recenterToMyLocation,
              child: Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: cardColor,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.18),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Icon(
                  Icons.my_location_rounded,
                  size: 18,
                  color: _myLocation != null ? kAmber : kSub,
                ),
              ),
            ),
          ),

          // ── Confirm card ───────────────────────────────────────
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: Container(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 32),
              decoration: BoxDecoration(
                color: cardColor,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(24),
                ),
                border: Border(top: BorderSide(color: borderColor)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.1),
                    blurRadius: 20,
                    offset: const Offset(0, -4),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: kAmber.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(
                          Icons.location_on_rounded,
                          color: kAmber,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _geocoding
                            ? Row(
                                children: [
                                  SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      color: kAmber,
                                      strokeWidth: 2,
                                    ),
                                  ),
                                  SizedBox(width: 8),
                                  Text(
                                    'Getting address...',
                                    style: TextStyle(color: kSub, fontSize: 13),
                                  ),
                                ],
                              )
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _address.isNotEmpty
                                        ? _address
                                        : 'Location selected',
                                    style: TextStyle(
                                      color: onSurface,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w500,
                                    ),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    _locationLocked
                                        ? 'Location pinned'
                                        : 'Drag the map to fine-tune the pin',
                                    style: TextStyle(
                                      color: _locationLocked
                                          ? const Color(0xFF10B981)
                                          : kSub,
                                      fontSize: 11,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Lat: ${_picked.latitude.toStringAsFixed(6)}  Lng: ${_picked.longitude.toStringAsFixed(6)}',
                                    style: TextStyle(
                                      color: kSub,
                                      fontSize: 10,
                                    ),
                                  ),
                                ],
                              ),
                      ),
                      if (!_geocoding) ...[
                        const SizedBox(width: 8),
                        GestureDetector(
                          onTap: () {
                            if (_isFavoriteCurrentLocation()) {
                              _clearFavoriteLocation();
                            } else {
                              _saveFavoriteLocation();
                            }
                          },
                          child: Icon(
                            _isFavoriteCurrentLocation()
                                ? Icons.star_rounded
                                : Icons.star_border_rounded,
                            color: _isFavoriteCurrentLocation()
                                ? const Color(0xFFF59E0B)
                                : kSub,
                            size: 24,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (_locationLocked) ...[
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: () {
                          setState(() => _locationLocked = false);
                          if (_useGoogleMaps) {
                            _googleMapController?.animateCamera(
                              CameraUpdate.newLatLng(_picked),
                            );
                          } else if (_osmMapReady) {
                            _osmController.move(
                              ll.LatLng(_picked.latitude, _picked.longitude),
                              _osmController.camera.zoom,
                            );
                          }
                        },
                        icon: const Icon(
                          Icons.edit_location_alt_outlined,
                          size: 16,
                        ),
                        label: const Text(
                          'Select Different Location',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: kAmber,
                          side: BorderSide(
                            color: kAmber.withValues(alpha: 0.6),
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(30),
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 10),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: ElevatedButton.icon(
                      onPressed: _geocoding ? null : _confirm,
                      icon: const Icon(Icons.check_rounded, size: 18),
                      label: const Text(
                        'Confirm Location',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: kAmber,
                        foregroundColor: Colors.black,
                        disabledBackgroundColor: kAmber.withValues(alpha: 0.4),
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(30),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
