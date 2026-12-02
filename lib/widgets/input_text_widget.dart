import 'package:flutter/material.dart';

class InputTextWidget extends StatelessWidget {
  final TextEditingController textEditingController;
  final IconData? icondata;
  final String? assetReference;
  final String labelString;
  final bool isObscure;
  final String? Function(String?)? validator;
  final Widget? suffixIcon;

  const InputTextWidget({
    super.key,
    required this.textEditingController,
    this.icondata,
    this.assetReference,
    required this.labelString,
    required this.isObscure,
    this.validator,
    this.suffixIcon,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A).withValues(alpha: 0.28),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
      ),
      child: TextFormField(
        controller: textEditingController,
        obscureText: isObscure,
        validator: validator,
        style: const TextStyle(color: Colors.white, fontSize: 15),
        cursorColor: const Color(0xFF60A5FA),
        decoration: InputDecoration(
          labelText: labelString,
          prefixIcon: icondata != null
              ? Icon(icondata, color: Colors.white70, size: 20)
              : assetReference != null
              ? Padding(
                  padding: const EdgeInsets.all(10),
                  child: Image.network(assetReference!, width: 20),
                )
              : null,
          suffixIcon: suffixIcon != null
              ? IconTheme(
                  data: const IconThemeData(color: Colors.white70),
                  child: suffixIcon!,
                )
              : null,
          labelStyle: const TextStyle(
            fontSize: 14,
            color: Colors.white70,
            letterSpacing: 0.3,
          ),
          floatingLabelStyle: const TextStyle(
            fontSize: 13,
            color: Color(0xFF60A5FA),
            fontWeight: FontWeight.w500,
          ),
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 18,
          ),
          errorStyle: const TextStyle(color: Color(0xFFFC8181), fontSize: 12),
        ),
      ),
    );
  }
}
