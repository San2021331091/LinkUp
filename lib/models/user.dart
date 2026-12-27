class User {
  final String? name,
      uid,
      referralCode,
      image,
      email,
      youtube,
      facebook,
      twitter,
      instagram;
  // ignore: non_constant_identifier_names
  final int? followers_count;
  final List<String>? following;

  /// Name safe to show in the UI. Some accounts have their raw user id
  /// (a UUID) saved as their name; never display that.
  String get displayName {
    final trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty) return 'LinkUp User';
    final uuid = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    );
    return uuid.hasMatch(trimmed) ? 'LinkUp User' : trimmed;
  }

  User({
    this.name,
    this.uid,
    this.referralCode,
    this.image,
    this.email,
    this.youtube,
    this.facebook,
    this.twitter,
    this.instagram,
    // ignore: non_constant_identifier_names
    this.followers_count,
    this.following,
  });

  // Create User from row data / JSON
  factory User.fromMap(Map<String, dynamic> data) {
    return User(
      name: data["name"] as String?,
      uid: data["uid"] as String?,
      referralCode: data["referral_code"] as String?,
      image: data["image"] as String?,
      email: data["email"] as String?,
      youtube: data["youtube"] as String?,
      facebook: data["facebook"] as String?,
      twitter: data["twitter"] as String?,
      instagram: data["instagram"] as String?,
      followers_count: data["followers_count"] as int?,
      following: (data["following"] as List<dynamic>?)
          ?.map((e) => e as String)
          .toList(),
    );
  }

  // Convert User object to JSON
  Map<String, dynamic> toJson() => {
    "name": name,
    "uid": uid,
    "referral_code": referralCode,
    "image": image,
    "email": email,
    "youtube": youtube,
    "facebook": facebook,
    "twitter": twitter,
    "instagram": instagram,
    "followers_count": followers_count,
    "following": following,
  };
}
