package moatwise;

/**
 * What the moisture solver needs to know about a porous material, as functions of the pressure
 * head h (metres of water; negative is suction, zero or above is saturated).
 */
public interface Hydraulics {
    /** Volumetric water content at pressure head h. */
    double theta(double h);

    /** Specific moisture capacity d theta / d h (1/m). */
    double capacity(double h);

    /** Hydraulic conductivity at pressure head h (m/s). */
    double conductivityAtHead(double h);

    /** Pressure head at water content theta (the inverse of theta(h); 0 when saturated). */
    double head(double theta);

    /** Water content that cannot be drained or evaporated by this model. */
    double residual();

    /** Water content when every pore is full. */
    double saturated();
}
