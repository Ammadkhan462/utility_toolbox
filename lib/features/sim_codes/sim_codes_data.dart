// Operator short codes for the Balance & SIM Codes tool.
//
// Every entry carries the page it was checked against. Only codes backed by
// the operator's own site, a regulator notice, or two or more reputable
// outlets that agree are included; codes with conflicting sources were left
// out on purpose (a wrong code is worse than a missing one). Re-check the
// whole file every release: networks renumber their menus without notice.
//
// "Menu" codes open the operator's USSD menu; the user picks the option.

/// What a code does. Order = order of the cards on screen.
enum SimCodeKind { balance, data, myNumber, packages, care, advance, dnd }

/// When the data file was last checked against its sources.
const simCodesLastChecked = 'Dec 2026';

class SimCode {
  const SimCode(
    this.kind,
    this.code, {
    required this.source,
    this.sms,
    this.menu = false,
  });

  /// SMS short code; [code] is the message body ('' = empty message).
  const SimCode.sms(
    this.kind, {
    required String to,
    required String text,
    required this.source,
  }) : sms = to,
       code = text,
       menu = false;

  final SimCodeKind kind;

  /// What to dial (`*111#`, `121`), or the SMS text when [sms] is set.
  final String code;

  /// Number to text instead of dialing.
  final String? sms;

  /// The code opens a menu instead of answering directly.
  final bool menu;

  /// Page this code was checked against (last checked: [simCodesLastChecked]).
  final String source;

  bool get isSms => sms != null;

  /// The short code shown big on the card.
  String get display => sms ?? code;
}

class SimOperator {
  const SimOperator({
    required this.id,
    required this.name,
    required this.country,
    required this.color,
    required this.codes,
  });

  final String id;
  final String name;

  /// ISO 3166-1 alpha-2.
  final String country;

  /// Brand-ish ARGB color for the operator avatar.
  final int color;
  final List<SimCode> codes;

  SimCode? codeFor(SimCodeKind kind) {
    for (final c in codes) {
      if (c.kind == kind) return c;
    }
    return null;
  }
}

const simCountries = ['PK', 'IN', 'BD', 'ID'];

// Sources shared by several entries.
const _ptaVas =
    'https://propakistani.pk/2026/06/10/track-any-hidden-mobile-subscriptions-quietly-draining-your-data-with-these-simple-codes/ '
    '(PTA directive; also ARY News, APP)';
const _traiVas = 'https://trai.gov.in/faqcategory/vas (TRAI: 155223 for all operators)';
const _traiDnd =
    'https://www.jio.com/help/faq/mobile/services/dnd/what-is-dnd ; '
    'https://www.airtel.in/blog/prepaid/how-to-register-your-mobile-number-for-dnd/ (TRAI 1909)';

const simOperators = <SimOperator>[
  // ── Pakistan ──────────────────────────────────────────────────────────────
  SimOperator(
    id: 'pk_jazz',
    name: 'Jazz',
    country: 'PK',
    color: 0xFFE30613,
    codes: [
      SimCode(SimCodeKind.balance, '*111#',
          source: 'https://jazz.com.pk/faqs ; https://propakistani.pk/how-to/how-to-check-jazz-balance/'),
      SimCode(SimCodeKind.data, '*6611#', menu: true,
          source: 'https://jazz.com.pk/prepaid/jazz-menu (Jazz Menu: balance, packages, remaining data)'),
      SimCode(SimCodeKind.myNumber, '*99#',
          source: 'https://jazz.com.pk/help-center/self-service-options/self-service-dial-codes'),
      SimCode(SimCodeKind.packages, '*6611#', menu: true,
          source: 'https://jazz.com.pk/prepaid/jazz-menu ; $_ptaVas'),
      SimCode(SimCodeKind.care, '111', source: 'https://jazz.com.pk/contact-us'),
      SimCode(SimCodeKind.advance, '*112#',
          source: 'https://jazz.com.pk/prepaid/jazz-advance ; https://jazz.com.pk/faqs'),
    ],
  ),
  SimOperator(
    id: 'pk_zong',
    name: 'Zong',
    country: 'PK',
    color: 0xFF8CC63F,
    codes: [
      SimCode(SimCodeKind.balance, '*222#', source: 'https://www.zong.com.pk/devices/mbb-faqs'),
      SimCode(SimCodeKind.data, '*102#',
          source: 'https://www.zong.com.pk/faqs ; https://www.zong.com.pk/zong-emergency-pack'),
      SimCode(SimCodeKind.myNumber, '*8#',
          source: 'https://www.zong.com.pk/devices/mbb-faqs ; https://propakistani.pk/how-to/how-to-check-zong-number/'),
      SimCode(SimCodeKind.packages, '*6611#', menu: true, source: _ptaVas),
      SimCode(SimCodeKind.care, '310', source: 'https://www.zong.com.pk/contact-us'),
      SimCode(SimCodeKind.advance, '*911#', source: 'https://www.zong.com.pk/vas/zong-advance-loan'),
    ],
  ),
  SimOperator(
    id: 'pk_telenor',
    name: 'Telenor',
    country: 'PK',
    color: 0xFF00A9E0,
    codes: [
      SimCode(SimCodeKind.balance, '*444#',
          source: 'https://www.telenor.com.pk/value-added-services/balance-inquiry/'),
      SimCode(SimCodeKind.data, '*999#',
          source: 'telenor.com.pk internet bundles pages ; urdupoint.com 2026'),
      SimCode.sms(SimCodeKind.myNumber, to: '7421', text: '',
          source: 'https://propakistani.pk/how-to/how-to-check-your-telenor-number/'),
      SimCode(SimCodeKind.packages, '*4444#', menu: true, source: _ptaVas),
      SimCode(SimCodeKind.care, '345',
          source: 'https://www.telenor.com.pk/help-support/resolution-of-complaints/'),
      SimCode(SimCodeKind.advance, '*0#',
          source: 'https://www.telenor.com.pk/value-added-services/emergency-load/'),
    ],
  ),
  SimOperator(
    id: 'pk_ufone',
    name: 'Ufone',
    country: 'PK',
    color: 0xFFF58220,
    codes: [
      SimCode(SimCodeKind.balance, '*124#', source: 'https://www.ufone.com/faqs/'),
      SimCode(SimCodeKind.data, '*706#',
          source: 'ufone.com offer pages ("remaining resources") ; phoneworld.com.pk'),
      SimCode(SimCodeKind.myNumber, '*780*3#',
          source: 'https://www.phoneworld.com.pk/how-to-check-ufone-number/ ; '
              'https://propakistani.pk/how-to/how-to-check-ufone-number-easiest-methods/'),
      SimCode(SimCodeKind.packages, '*6869#', menu: true, source: _ptaVas),
      SimCode(SimCodeKind.care, '333', source: 'https://www.ufone.com/faqs/'),
      SimCode(SimCodeKind.advance, '*456#', source: 'https://www.ufone.com/uadvance/'),
    ],
  ),

  // ── India ─────────────────────────────────────────────────────────────────
  SimOperator(
    id: 'in_jio',
    name: 'Jio',
    country: 'IN',
    color: 0xFF0F3CC9,
    codes: [
      SimCode(SimCodeKind.balance, '*333#', menu: true,
          source: 'https://www.gizbot.com/jio-balance-check-number-2/ ; digit.in ; cashify.in 2026'),
      SimCode(SimCodeKind.myNumber, '*1#', source: 'digit.in ; gizbot.com ; businessinsider.in'),
      SimCode(SimCodeKind.packages, '155223', source: '$_traiVas ; Jio Telecom Consumer Charter 2025'),
      SimCode(SimCodeKind.care, '199', source: 'Jio Telecom Consumer Charter 2025 ; jio.com help FAQ'),
      SimCode(SimCodeKind.dnd, '1909', source: _traiDnd),
    ],
  ),
  SimOperator(
    id: 'in_airtel',
    name: 'Airtel',
    country: 'IN',
    color: 0xFFE40000,
    codes: [
      SimCode(SimCodeKind.balance, '*123#',
          source: 'https://www.airtel.in/blog/postpaid/check-airtel-balance-via-sms-missed-call-ussd-code/'),
      SimCode(SimCodeKind.data, '*121#', menu: true,
          source: 'https://www.airtel.in/blog/prepaid/quick-read-on-what-is-a-ussd-code-list-of-ussd-codes/'),
      SimCode(SimCodeKind.myNumber, '*282#',
          source: 'https://www.airtel.in/blog/airtel-app/how-to-check-airtel-number/'),
      SimCode.sms(SimCodeKind.packages, to: '121', text: 'STOP',
          source: 'https://www.airtel.in/prepaid-support'),
      SimCode(SimCodeKind.care, '121', source: 'https://www.airtel.in/prepaid-support'),
      SimCode(SimCodeKind.advance, '*567*3#',
          source: 'https://www.airtel.in/mobile/terms-conditions/data-loan (data loan)'),
      SimCode(SimCodeKind.dnd, '1909', source: _traiDnd),
    ],
  ),
  SimOperator(
    id: 'in_vi',
    name: 'Vi',
    country: 'IN',
    color: 0xFFEE2A24,
    codes: [
      SimCode(SimCodeKind.balance, '*199#', menu: true,
          source: 'https://www.myvi.in/faqs (how-to-check-prepaid-balance)'),
      SimCode(SimCodeKind.data, '*199*1*2#', source: 'https://www.myvi.in/blog/how-much-data-left-in-my-phone'),
      SimCode(SimCodeKind.packages, '155223',
          source: '$_traiVas ; https://www.myvi.in/help-support/vi-customer-care-number'),
      SimCode(SimCodeKind.care, '199', source: 'https://www.myvi.in/help-support/vi-customer-care-number'),
      SimCode(SimCodeKind.dnd, '1909', source: 'https://www.myvi.in/help-support/vi-customer-care-number'),
    ],
  ),
  SimOperator(
    id: 'in_bsnl',
    name: 'BSNL',
    country: 'IN',
    color: 0xFF1D4F91,
    codes: [
      SimCode(SimCodeKind.balance, '*123#', source: 'https://www.bsnl.co.in/faq/bsnl_mobile_prepaid.html'),
      SimCode(SimCodeKind.data, '*124#', source: 'telecomtalk.info ; paytm.com 2025 ; businessinsider.in'),
      SimCode(SimCodeKind.packages, '155223', source: _traiVas),
      SimCode(SimCodeKind.care, '1503', source: 'https://www.bsnl.co.in/customer-care.html'),
      SimCode(SimCodeKind.dnd, '1909', source: 'https://ne2.bsnl.co.in/ndnc.html'),
    ],
  ),

  // ── Bangladesh ────────────────────────────────────────────────────────────
  SimOperator(
    id: 'bd_gp',
    name: 'Grameenphone',
    country: 'BD',
    color: 0xFF19AAF8,
    codes: [
      SimCode(SimCodeKind.balance, '*566#',
          source: 'grameenphone.com internet packages + campaign FAQ ; bangladeshpost.net 2021'),
      SimCode(SimCodeKind.data, '*121*1*4#',
          source: 'https://www.grameenphone.com/bn/general-information-about-internet-packs'),
      SimCode(SimCodeKind.myNumber, '*2#',
          source: 'https://www.grameenphone.com/personal/plans-offers/offers/gp-tourist-sim ; '
              'https://bangladeshpost.net/posts/how-to-check-your-own-phone-number-69138'),
      SimCode(SimCodeKind.packages, '*121*6*1#', menu: true,
          source: 'https://www.grameenphone.com/useful-information (deactivate VAS)'),
      SimCode(SimCodeKind.care, '121', source: 'https://www.grameenphone.com/useful-information'),
    ],
  ),
  SimOperator(
    id: 'bd_robi',
    name: 'Robi',
    country: 'BD',
    color: 0xFFE2231A,
    codes: [
      SimCode(SimCodeKind.balance, '*222#',
          source: 'robi.com.bd account & bills page ; bangladeshpost.net 2021'),
      SimCode(SimCodeKind.data, '*3#', source: 'robi.com.bd ACE migration + internet pack pages'),
      SimCode(SimCodeKind.myNumber, '*2#', source: 'robi.com.bd contact-us ; robi.com.bd ACE migration page'),
      SimCode(SimCodeKind.care, '121', source: 'https://www.robi.com.bd/en/support'),
    ],
  ),
  SimOperator(
    id: 'bd_airtel',
    name: 'Airtel',
    country: 'BD',
    color: 0xFFE40000,
    codes: [
      SimCode(SimCodeKind.data, '*3#', source: 'bd.airtel.com internet pack pages'),
      SimCode(SimCodeKind.care, '121', source: 'https://www.bd.airtel.com/en/support'),
    ],
  ),
  SimOperator(
    id: 'bd_banglalink',
    name: 'Banglalink',
    country: 'BD',
    color: 0xFFF58220,
    codes: [
      SimCode(SimCodeKind.balance, '*121*1#', source: 'banglalink.net new-SIM offer + MNP pages'),
      SimCode(SimCodeKind.data, '*121*1#', source: 'banglalink.net MNP + new-SIM pages'),
      SimCode(SimCodeKind.myNumber, '*511#',
          source: 'https://www.banglalink.net/business/packages ; bangladeshpost.net 2021'),
      SimCode(SimCodeKind.care, '121', source: 'banglalink.net VoWiFi + contact pages'),
      SimCode(SimCodeKind.advance, '*121*5#',
          source: 'https://www.banglalink.net/en/prepaid/others/emergency-balance'),
    ],
  ),
  SimOperator(
    id: 'bd_teletalk',
    name: 'Teletalk',
    country: 'BD',
    color: 0xFF6CB33E,
    codes: [
      SimCode(SimCodeKind.balance, '*152#', source: 'teletalk.com.bd FAQ ; vas.teletalk.com.bd/help.php'),
      SimCode(SimCodeKind.data, '*152#', source: 'https://www.teletalk.com.bd/internet/regular-data-packs'),
      SimCode(SimCodeKind.myNumber, '*551#', source: 'teletalk.com.bd FAQ ; bangladeshpost.net 2021'),
      SimCode(SimCodeKind.care, '121', source: 'https://www.teletalk.com.bd/customer-care-center/call-center'),
    ],
  ),

  // ── Indonesia ─────────────────────────────────────────────────────────────
  SimOperator(
    id: 'id_telkomsel',
    name: 'Telkomsel',
    country: 'ID',
    color: 0xFFEC2028,
    codes: [
      SimCode(SimCodeKind.balance, '*888#', menu: true,
          source: 'https://www.telkomsel.com/about-us/blogs/kode-umb-telkomsel-yang-perlu-kamu-ketahui'),
      SimCode(SimCodeKind.data, '*363#', menu: true,
          source: 'telkomsel.com cara-cek-kuota-telkomsel-langsung-lewat-kode-sms-dan-aplikasi'),
      SimCode(SimCodeKind.myNumber, '*808#', source: 'https://www.telkomsel.com/vas/check-number'),
      SimCode(SimCodeKind.care, '188', source: 'https://www.telkomsel.com/vas/check-number'),
      SimCode(SimCodeKind.advance, '*505#', menu: true,
          source: 'telkomsel.com cara-pinjam-pulsa-telkomsel-mudah-dan-cepat (2024)'),
    ],
  ),
  SimOperator(
    id: 'id_indosat',
    name: 'Indosat Ooredoo (IM3)',
    country: 'ID',
    color: 0xFFFFC20E,
    codes: [
      SimCode(SimCodeKind.balance, '*888#', menu: true, source: 'https://care.im3.id/s/article/Cek-Pulsa'),
      SimCode.sms(SimCodeKind.data, to: '363', text: 'USAGE',
          source: 'https://care.im3.id/s/article/Cara-Cek-Kuota-Internet-IM3'),
      SimCode(SimCodeKind.myNumber, '*888*30#', source: 'https://care.im3.id/s/article/Cara-Cek-Nomor-IM3'),
      SimCode(SimCodeKind.care, '185', source: 'https://care.im3.id/s/article/Cara-Cek-Nomor-IM3'),
    ],
  ),
  SimOperator(
    id: 'id_tri',
    name: 'Tri (3)',
    country: 'ID',
    color: 0xFF8E2C8E,
    codes: [
      SimCode(SimCodeKind.balance, '*888#', menu: true,
          source: 'https://care.tri.co.id/s/article/3-cara-cek-pulsa-kuota-dan-masa-aktif-kartu-tri'),
      SimCode.sms(SimCodeKind.data, to: '234', text: 'INFO KUOTA',
          source: 'https://care.tri.co.id/s/article/Cara-Cek-Sisa-Kuota-Tri'),
      SimCode(SimCodeKind.myNumber, '*888#', menu: true,
          source: 'https://care.tri.co.id/s/article/3-cara-cek-pulsa-kuota-dan-masa-aktif-kartu-tri'),
      SimCode(SimCodeKind.packages, '*888#', menu: true,
          source: 'https://care.tri.co.id/s/article/Cara-Stop-Paket-Internet-Tri'),
      SimCode(SimCodeKind.care, '132',
          source: 'https://care.tri.co.id/s/article/3-cara-cek-pulsa-kuota-dan-masa-aktif-kartu-tri'),
    ],
  ),
  SimOperator(
    id: 'id_xl',
    name: 'XL',
    country: 'ID',
    color: 0xFF0A4DA2,
    codes: [
      SimCode(SimCodeKind.balance, '*808#', menu: true, source: 'https://www.xl.co.id/blog/cara-mengecek-pulsa-xl'),
      SimCode(SimCodeKind.data, '*808#', menu: true,
          source: 'https://www.xl.co.id/blog/cek-kuota-xl-paling-mudah-ada-yang-baru-lewat-dial-number'),
      SimCode(SimCodeKind.myNumber, '*808#', menu: true,
          source: 'https://www.xl.co.id/blog/cara-cek-nomor-xl-dengan-mudah-dan-tanpa-biaya'),
      SimCode(SimCodeKind.care, '817', source: 'https://www.xl.co.id/bantuan/layanan-lainnya'),
      SimCode(SimCodeKind.advance, '*811#', menu: true, source: 'https://www.xl.co.id/pulsa-later'),
    ],
  ),
  SimOperator(
    id: 'id_axis',
    name: 'Axis',
    country: 'ID',
    color: 0xFF6A1B9A,
    codes: [
      SimCode(SimCodeKind.balance, '*808#', menu: true,
          source: 'https://www.axis.co.id/bantuan/nelpon-sms/cara-cek-pulsa'),
      SimCode(SimCodeKind.data, '*808#', menu: true, source: 'https://www.axis.co.id/blog/kode-dial-axis'),
      SimCode(SimCodeKind.myNumber, '*808#', menu: true, source: 'https://www.axis.co.id/blog/cara-cek-nomor-axis'),
      SimCode(SimCodeKind.care, '838', source: 'axis.co.id help + blog pages'),
    ],
  ),
  SimOperator(
    id: 'id_smartfren',
    name: 'Smartfren',
    country: 'ID',
    color: 0xFFE6007E,
    codes: [
      SimCode(SimCodeKind.balance, '*999#', source: 'Smartfren FAQ ; liputan6.com ; viva.co.id'),
      SimCode(SimCodeKind.data, '*995#', source: 'https://inet.detik.com/tips-dan-trik/d-7160695'),
      SimCode.sms(SimCodeKind.myNumber, to: '995', text: 'CEK',
          source: 'Smartfren FAQ ; inet.detik.com (reply includes your number)'),
      SimCode(SimCodeKind.care, '888', source: 'liputan6.com 2025 ; inet.detik.com 2024'),
    ],
  ),
];

SimOperator? simOperatorById(String? id) {
  for (final o in simOperators) {
    if (o.id == id) return o;
  }
  return null;
}

List<SimOperator> simOperatorsIn(String country) =>
    simOperators.where((o) => o.country == country).toList();
